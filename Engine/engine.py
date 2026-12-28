"""Private JSON-lines bridge between RGNode Manager and Reticulum."""

import base64
import ipaddress
import json
import multiprocessing
import os
from pathlib import Path
import re
import sys
import tempfile
import threading
import time
import uuid
from collections import deque
from decimal import Decimal
import LXMF
import RNS
from RNS.Interfaces.TCPInterface import TCPClientInterface
from RNS.vendor.configobj import ConfigObj
import firmware
import firmware_bundle
from firmware_pacing import Radio
import neighbour_names
import neighbours
import protocol
import telemetry

TYPE_FIELD = 0xFB
DATA_FIELD = 0xFC
CUSTOM_TYPE = b"rgfw"
MAX_PAYLOAD = 275
MAX_LINE = 65536
PATH_TIMEOUT = 120
REPLY_WINDOWS = (15, 30, 60)
REBOOT_WINDOWS = (15, 30, 60, 90, 105)


class EngineError(Exception):
    """Report a safe error to the app without exposing internal diagnostics."""


def tcp_interfaces(servers):
    """Build TCP client sections after validating each config value."""
    if not isinstance(servers, list) or not 1 <= len(servers) <= 64:
        raise EngineError("Add at least one TCP server and at most 64.")
    sections = []
    for index, server in enumerate(servers, 1):
        host = server["host"].strip()
        port = server["port"]
        if not re.fullmatch(r"[0-9]{1,5}", port) or not 1 <= int(port) <= 65535:
            raise EngineError("Check the TCP server port.")
        if ":" in host:
            host = str(ipaddress.IPv6Address(host.removeprefix("[").removesuffix("]")))
            if "%" in host:
                raise EngineError("Scoped IPv6 addresses are unavailable.")
        elif not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9.-]{0,252}", host):
            raise EngineError("Check the TCP server address.")
        sections.append(
            f"[[TCP {index}]]\ntype = TCPClientInterface\nenabled = Yes\n"
            f"target_host = {host}\ntarget_port = {int(port)}\n"
        )
    return "".join(sections)


def usb_interface(link):
    """Convert the UI radio units to RNode's hertz and integer parameters."""
    port = link["usb"]
    if not re.fullmatch(r"/dev/(?:cu|tty)\.[A-Za-z0-9_.-]+", port) or not Path(port).is_char_device():
        raise EngineError("Connect the RNode and choose its serial port.")
    frequency = link["usbFreq"].removesuffix(" MHz")
    bandwidth = link["usbBW"].removesuffix(" kHz")
    if not re.fullmatch(r"[0-9]{1,4}(?:\.[0-9]{1,6})?", frequency) or not re.fullmatch(
        r"[0-9]{1,4}(?:\.[0-9]{1,3})?", bandwidth
    ):
        raise EngineError("Check the radio frequency and bandwidth.")
    hz = int(Decimal(frequency) * 1_000_000)
    bw = int(Decimal(bandwidth) * 1000)
    sf = int(link["usbSF"].removeprefix("SF"))
    cr = int(link["usbCR"].removeprefix("4/"))
    power = int(link["usbPower"].removesuffix(" dBm"))
    if not (137_000_000 <= hz <= 3_000_000_000 and 7800 <= bw <= 1_625_000
            and 5 <= sf <= 12 and 5 <= cr <= 8 and 0 <= power <= 37):
        raise EngineError("Check the RNode radio parameters.")
    return (
        "[[USB]]\ntype = RNodeInterface\nenabled = Yes\n"
        f"port = {port}\nfrequency = {hz}\nbandwidth = {bw}\n"
        f"spreadingfactor = {sf}\ncodingrate = {cr}\ntxpower = {power}\n"
    )


def shared_options():
    """Match the local daemon without importing its interfaces or credentials."""
    for directory in (Path("/etc/reticulum"), Path.home() / ".config/reticulum", Path.home() / ".reticulum"):
        path = directory / "config"
        if path.is_file():
            settings = ConfigObj(str(path), interpolation=False).get("reticulum", {})
            result = ""
            for name in ("shared_instance_port", "shared_instance_type", "instance_name"):
                if name in settings and re.fullmatch(r"[A-Za-z0-9_.-]{1,80}", settings[name]):
                    result += f"{name} = {settings[name]}\n"
            return result
    return ""


def connect(storage, link):
    """Start the single RNS instance and verify the requested transport."""
    mode = link["mode"]
    config = "[reticulum]\nenable_transport = No\n"
    shared = mode == "Local instance"
    if shared:
        config += "share_instance = Yes\n" + shared_options() + "[interfaces]\n"
    else:
        config += "share_instance = No\n[interfaces]\n"
        if mode == "TCP servers":
            config += tcp_interfaces(link["servers"])
            # One unreachable host must not hold up the remaining interfaces.
            TCPClientInterface.SYNCHRONOUS_START = False
        elif mode == "LoRa USB":
            config += usb_interface(link)
        else:
            raise EngineError("Choose a Reticulum connection.")
    directory = storage / "reticulum"
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", dir=directory, delete=False) as file:
        file.write(config)
    os.replace(file.name, directory / "config")
    try:
        runtime = RNS.Reticulum(
            configdir=str(directory), loglevel=RNS.LOG_NONE, require_shared_instance=shared
        )
    except SystemError as error:
        raise EngineError("Start a local Reticulum instance with sharing enabled.") from error
    if shared:
        if not runtime.is_connected_to_shared_instance:
            raise EngineError("Could not attach to the local Reticulum instance.")
    else:
        deadline = time.monotonic() + 8
        while not any(interface.online for interface in RNS.Transport.interfaces):
            if time.monotonic() >= deadline:
                if mode == "LoRa USB":
                    raise EngineError("The RNode did not start. Check the serial port and radio settings.")
                raise EngineError("Could not connect to any TCP server.")
            time.sleep(0.1)
    return runtime


class Session:
    """Manage one LXMF address with one active request at a time."""

    def __init__(self, request):
        """Keep the supplied delivery identity in memory only."""
        key = base64.b64decode(request.pop("identity"), validate=True)
        if len(key) != 64:
            raise EngineError("Invalid Reticulum identity.")
        self.identity = RNS.Identity.from_bytes(key)
        if self.identity is None:
            raise EngineError("Could not load the Reticulum identity.")
        storage = Path(request["storage"])
        if not storage.is_absolute() or storage.resolve() != Path.cwd() or Path.cwd() == Path("/"):
            raise EngineError("Invalid app storage location.")
        if any((storage / name).is_symlink() for name in ("reticulum", "lxmf")):
            raise EngineError("Invalid app storage directory.")
        link = request["link"]
        self.mode = link["mode"]
        self.tcp = self.mode == "TCP servers"
        self.runtime = connect(storage, link)
        self.usb_radio = None
        if self.mode == "LoRa USB":
            self.usb_radio = Radio(int(link["usbSF"].removeprefix("SF")),
                                   int(Decimal(link["usbBW"].removesuffix(" kHz")) * 1000),
                                   int(link["usbCR"].removeprefix("4/")))
        self.radio_settings = {}
        self.router = LXMF.LXMRouter(identity=self.identity, storagepath=str(storage), autopeer=False)
        self.local = self.router.register_delivery_identity(self.identity, display_name="RGNode Manager")
        self.arrived = threading.Condition()
        self.replies = deque(maxlen=32)
        self.node = None
        self.last_path = {}
        self.last_announce = float("-inf")
        self.names = neighbour_names.Resolver()
        self.pending_telemetry = None
        self.last_telemetry = {}
        self.router.register_delivery_callback(self.receive)

    def receive(self, message):
        """Admit only signed RGNode frames addressed to this session by the selected node."""
        if message.signature_validated is not True or message.destination_hash != self.local.hash:
            return
        fields = message.fields
        if not isinstance(fields, dict):
            return
        received = time.monotonic()
        with self.arrived:
            if self.node is None or message.source_hash != self.node.hash:
                return
            if self.pending_telemetry is not None:
                if self.pending_telemetry.accept(message, received):
                    self.arrived.notify()
                return
            if fields.get(TYPE_FIELD) != CUSTOM_TYPE or LXMF.FIELD_TELEMETRY in fields:
                return
            data = fields.get(DATA_FIELD)
            if not isinstance(data, bytes) or not 1 <= len(data) <= MAX_PAYLOAD:
                return
            self.replies.append((received, data))
            self.arrived.notify()

    def announce(self):
        """Announce our return address and wait for Reticulum's first proof of work."""
        now = time.monotonic()
        if now - self.last_announce >= 60:
            self.router.announce(self.local.hash)
            self.last_announce = now
        if self.local.stamp is None:
            self.progress(message="Preparing this Mac’s first announce. This can take several minutes.")
            started = time.monotonic()
            while self.local.stamp is None:
                if self.cancelled.wait(0.25):
                    raise InterruptedError
                if time.monotonic() - started > 300:
                    raise EngineError("Reticulum is still preparing the network stamp. Retry in a few minutes.")
            self.last_announce = time.monotonic()

    def request_path(self, address):
        """Limit path requests on slow, shared radio links."""
        now = time.monotonic()
        if now - self.last_path.get(address, float("-inf")) >= 15:
            RNS.Transport.request_path(address)
            self.last_path[address] = now

    def select(self, address, cancelled, progress):
        """Wait for an authenticated announce and an active path to the exact address."""
        if not re.fullmatch(r"[0-9a-fA-F]{32}", address):
            raise EngineError("Enter the node's 32-digit hexadecimal LXMF address.")
        key = bytes.fromhex(address)
        if key == self.local.hash:
            raise EngineError("Enter the node address instead of your own address.")
        self.cancelled = cancelled
        self.progress = progress
        if cancelled.is_set():
            raise InterruptedError
        self.announce()
        # A newly enabled RGNode may need minutes to prepare its own first announce.
        started = time.monotonic()
        next_status = started
        while not cancelled.is_set():
            identity = RNS.Identity.recall(key)
            if identity is not None and RNS.Transport.has_path(key):
                node = RNS.Destination(identity, RNS.Destination.OUT, RNS.Destination.SINGLE, "lxmf", "delivery")
                if node.hash != key:
                    raise EngineError("The node identity does not match the LXMF address.")
                with self.arrived:
                    if self.node is None or self.node.hash != key:
                        self.radio_settings = {}
                    self.node = node
                    self.replies.clear()
                return
            now = time.monotonic()
            if now >= next_status or now - started >= PATH_TIMEOUT:
                offline = self.tcp and not any(
                    isinstance(interface, TCPClientInterface) and interface.online
                    for interface in RNS.Transport.interfaces
                )
                if offline:
                    state = "TCP disconnected. Waiting to reconnect"
                    failure = "TCP disconnected. Check the server and port in Connection, then retry."
                elif identity is None:
                    state = "Waiting for LXMF announce"
                    failure = ("No announce received. Check Telemetry Address (LXMF) in RGNode Setup. "
                               "A new board may need several minutes for its first announce.")
                else:
                    state = "Node identity known. Waiting for a route"
                    failure = "Node identity known, but no current route. Check the node’s connection and retry."
                if now - started >= PATH_TIMEOUT:
                    raise EngineError(failure)
                prefix = "TCP connected · " if self.tcp and not offline else ""
                progress(message=f"{prefix}{state} · {int(now - started)} / {PATH_TIMEOUT} s")
                next_status = now + 5
            self.request_path(key)
            cancelled.wait(0.25)
        raise InterruptedError

    def transmit(self, data):
        """Send exactly one opportunistic LXMF packet without an outbound retry queue."""
        if not isinstance(data, bytes) or not 1 <= len(data) <= MAX_PAYLOAD:
            raise EngineError("The request does not fit in one RGNode packet.")
        if data[0] in (firmware.OFFER, firmware.DATA, firmware.DATA | firmware.REPORT,
                       firmware.ACTIVATE, firmware.CONFIRM):
            firmware.require_route(self.firmware_route())
        self._packet({TYPE_FIELD: CUSTOM_TYPE, DATA_FIELD: data}).send()

    def _packet(self, fields):
        """Sign a single packet and refuse LXMF's automatic fallback to another method."""
        message = LXMF.LXMessage(self.node, self.local, fields=fields, desired_method=LXMF.LXMessage.OPPORTUNISTIC)
        message.defer_stamp = False
        message.pack()
        if message.method != LXMF.LXMessage.OPPORTUNISTIC:
            raise EngineError("The request does not fit in one LXMF packet.")
        return message

    def read_telemetry(self, page=None):
        """Share one per-node reply budget between sensor readings and every neighbours page."""
        now = time.monotonic()
        self.last_telemetry = {
            node: sent for node, sent in self.last_telemetry.items() if now - sent < telemetry.INTERVAL
        }
        if self.node.hash in self.last_telemetry:
            raise EngineError("Wait at least 60 seconds between telemetry requests to this node.")
        fields = neighbours.request_fields(*page) if page else telemetry.request_fields(time.time())
        message = self._packet(fields)
        with self.arrived:
            if self.cancelled.is_set():
                raise InterruptedError
            started = time.monotonic()
            pending = (neighbours.Pending(message.timestamp, started, *page) if page
                       else telemetry.Pending(message.timestamp, started))
            self.pending_telemetry = pending
            self.last_telemetry[self.node.hash] = pending.started
        try:
            # Snapshot only the path selected for this telemetry request, never a later radio page.
            route = None
            if page is None:
                try:
                    route = self.route_snapshot()
                except Exception:
                    # A concurrent path change must not prevent a normal telemetry exchange.
                    pass
            message.send()
            subject = "radio neighbours" if page else "telemetry"
            self.progress(step=1, message=f"Waiting for signed {subject} from the node.")
            with self.arrived:
                while not self.cancelled.is_set():
                    if pending.result is not None or pending.error:
                        # The board's cooldown starts at reply time, possibly well after sending.
                        self.last_telemetry[self.node.hash] = time.monotonic()
                        if pending.error:
                            self.progress(step=2, message="Received a signed response from the node.")
                            raise EngineError(pending.error)
                        if route and route["connection"] != "unknown":
                            return dict(pending.result, route=route)
                        return pending.result
                    remaining = pending.deadline - time.monotonic()
                    if remaining <= 0:
                        if page:
                            raise EngineError("Timed out waiting for signed radio neighbours from the node.")
                        raise EngineError("Timed out waiting for signed telemetry. Check that telemetry is enabled "
                                          "and this Mac’s LXMF address is listed as a requester.")
                    self.arrived.wait(min(remaining, 0.25))
                raise InterruptedError
        finally:
            with self.arrived:
                self.pending_telemetry = None

    def firmware_route(self):
        """Use the same path observation for firmware review and transfer checks."""
        return self.route_snapshot()

    def route_snapshot(self):
        """Report only the Mac's first interface and RNS hop count, never an address."""
        key = self.node.hash
        interface = RNS.Transport.next_hop_interface(key)
        hops = RNS.Transport.hops_to(key)
        if (interface is None or not interface.online or not RNS.Transport.has_path(key)
                or type(hops) is not int or not 0 <= hops <= 255):
            return dict(connection="unknown", hops=0)
        if self.mode == "Local instance":
            connection = "local"
        elif self.mode == "LoRa USB":
            connection = "lora"
        elif isinstance(interface, TCPClientInterface):
            connection = "tcp"
        else:
            connection = "reticulum"
        return dict(connection=connection, hops=hops)

    def firmware_radio(self):
        """Prefer the transmitting USB modem. A remote board can only suggest last-hop timing."""
        return self.usb_radio or Radio.from_settings(self.radio_settings)

    def _direct_tcp(self):
        """Use fast checks only for the selected destination on a one-hop TCP path."""
        if not self.tcp or RNS.Transport.hops_to(self.node.hash) != 1:
            return None
        interface = RNS.Transport.next_hop_interface(self.node.hash)
        return interface if isinstance(interface, TCPClientInterface) else None

    def _receive_until(self, started, deadline, expected, accepts, allow_cancel):
        """Wake on a matching signed reply, cancellation or the next scheduled check."""
        with self.arrived:
            while True:
                if self.cancelled.is_set() and not allow_cancel:
                    raise InterruptedError
                while self.replies:
                    received, reply = self.replies.popleft()
                    if received >= started and reply[0] == expected and (accepts is None or accepts(reply)):
                        return reply
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    return None
                self.arrived.wait(min(0.25, remaining))

    def _restart_status(self, started, windows, accepts, allow_cancel):
        """Poll only status, resuming immediately on TCP reconnect and pacing relayed requests."""
        deadline = started
        next_probe = started
        last_socket = None
        last_display = None
        for attempt, seconds in enumerate(windows):
            deadline += seconds
            first = True
            while (now := time.monotonic()) < deadline:
                if self.cancelled.is_set() and not allow_cancel:
                    raise InterruptedError
                elapsed = int(now - started)
                direct = self._direct_tcp()
                if direct is None:
                    state = "Waiting for a signed reply via Reticulum"
                    send = first
                elif not direct.online:
                    state = "Waiting for TCP to reconnect"
                    send = False
                else:
                    state = "TCP connected. Waiting for signed status"
                    reconnected = direct.socket is not last_socket
                    send = reconnected or now >= next_probe
                    if reconnected:
                        # The rebooted node may have lost its return path. Restrict this
                        # announce to the selected TCP interface, including on multi-server setups.
                        self.router.announce(self.local.hash, attached_interface=direct)
                        self.last_announce = now
                        last_socket = direct.socket
                    next_interval = 2 if elapsed < 60 else 5 if elapsed < 120 else 10
                    if send:
                        next_probe = now + next_interval
                if last_display != (state, elapsed):
                    self.progress(message=f"{state} · {elapsed} s")
                    last_display = (state, elapsed)
                if first and attempt and (direct is None or direct.online):
                    self.announce()
                    self.request_path(self.node.hash)
                if send:
                    if self.cancelled.is_set() and not allow_cancel:
                        raise InterruptedError
                    self.transmit(bytes([protocol.REQUEST_STATUS]))
                first = False
                reply = self._receive_until(started, min(deadline, now + 0.25), protocol.STATUS, accepts, allow_cancel)
                if reply is not None:
                    return reply
        raise TimeoutError

    def ask(self, data, expected, *, restarting=False, allow_cancel=False, accepts=None):
        """Retry the same request and ticket until a fresh, matching reply arrives."""
        started = time.monotonic()
        windows = REBOOT_WINDOWS if restarting else REPLY_WINDOWS
        if allow_cancel and self.cancelled.is_set():
            windows = (15,)
        if restarting and expected == protocol.STATUS and data == bytes([protocol.REQUEST_STATUS]):
            return self._restart_status(started, windows, accepts, allow_cancel)
        for attempt, seconds in enumerate(windows):
            if self.cancelled.is_set() and not allow_cancel:
                raise InterruptedError
            if attempt:
                self.progress(message=f"Still waiting for the node. Retrying ({attempt + 1} of {len(windows)}).")
                self.announce()
                self.request_path(self.node.hash)
            if self.cancelled.is_set() and not allow_cancel:
                raise InterruptedError
            self.transmit(data)
            reply = self._receive_until(started, time.monotonic() + seconds, expected, accepts, allow_cancel)
            if reply is not None:
                return reply
        raise TimeoutError


def execute(session, request, cancelled, progress):
    """Run one node operation and report failures without sensitive input."""
    try:
        candidate = getattr(session, "candidate", None)
        session.candidate = None
        session.select(request["node"], cancelled, progress)
        if request["op"] in ("telemetry", "neighbours"):
            page = (request.get("table"), request.get("offset")) if request["op"] == "neighbours" else None
            return {"event": "done", **session.read_telemetry(page)}
        if request["op"] == "firmwareInfo":
            return {"event": "done", "firmware": firmware.inspect_node(session, progress)}
        if request["op"] == "firmwarePrepare":
            session.candidate = firmware_bundle.prepare(session, request, progress)
            return {"event": "done", "patch": session.candidate.summary()}
        if request["op"] == "firmwareInstall":
            firmware_bundle.send(session, request, progress, candidate)
            return {"event": "done"}
        if request["op"] == "read":
            progress(message="Waiting for signed settings from the node.")
            values = protocol.read(request.get("keys"), session.ask, progress)
        else:
            values = protocol.apply(request["values"], session.ask, progress)
        # Retain only validated modem parameters in memory, scoped to this destination.
        for field in ("sf", "bw", "cr", "air15", "air60", "airTransit"):
            if field in values:
                session.radio_settings[field] = values[field]
        result = {"event": "done", "values": values}
        if request["op"] == "read":
            result["nodeIdentity"] = session.node.identity.hash.hex()
        return result
    except (EngineError, protocol.ProtocolError) as error:
        return {"event": "error", "message": str(error)}
    except InterruptedError:
        return {"event": "error", "message": "Request cancelled."}
    except TimeoutError:
        return {"event": "error", "message": "Timed out waiting for a signed response from the node."}
    except Exception:
        return {"event": "error", "message": "Request failed. Check your settings and connection."}


class Bridge:
    """Serialize IPC events while keeping cancellation available during radio waits."""

    def __init__(self, output):
        """Create an idle bridge without starting any network services."""
        self.output = output
        self.lock = threading.RLock()
        self.session = None
        self.active = None
        self.worker = None
        self.cancelled = threading.Event()

    def emit(self, identifier, event, **fields):
        """Write one complete UTF-8 reply to the app's private pipe."""
        reply = json.dumps(dict(id=identifier, event=event, **fields)).encode() + b"\n"
        with self.lock:
            self.output.write(reply)
            self.output.flush()

    def operate(self, request):
        """Finish a transaction before accepting another request."""
        identifier = request["id"]
        result = execute(
            self.session, request, self.cancelled,
            lambda **fields: self.emit(identifier, "progress", **fields),
        )
        with self.lock:
            self.active = None
            self.emit(identifier, **result)

    def dispatch(self, request):
        """Return false on shutdown or failed startup, as RNS is a process singleton."""
        identifier = request["id"]
        operation = request["op"]
        if operation == "shutdown":
            return False
        if operation == "cancel":
            if self.active == identifier:
                self.cancelled.set()
        elif self.active:
            self.emit(identifier, "error", message="A request is already in progress.")
        elif operation == "start" and self.session is None:
            try:
                self.session = Session(request)
            except EngineError as error:
                self.emit(identifier, "error", message=str(error))
                return False
            except Exception:
                self.emit(identifier, "error", message="Could not start Reticulum. Check your connection settings.")
                return False
            self.emit(identifier, "done", address=self.session.local.hash.hex())
        elif self.session is not None and operation == "neighbourNames":
            # Never select a node, announce our identity or reserve the telemetry channel for names.
            try:
                labels = self.session.names.lookup(request.get("keys"))
                self.emit(identifier, "done", values=labels)
            except Exception:
                self.emit(identifier, "error", message="Neighbour names unavailable.")
        elif self.session is not None and operation in (
            "read", "set", "telemetry", "neighbours", "firmwareInfo", "firmwarePrepare", "firmwareInstall"
        ):
            self.active = identifier
            self.cancelled.clear()
            self.worker = threading.Thread(target=self.operate, args=(request,), daemon=True)
            self.worker.start()
        else:
            self.emit(identifier, "error", message="Invalid request for this session.")
        return True

    def serve(self, stream):
        """Bound each untrusted JSON line and stop on EOF, including app termination."""
        try:
            while line := stream.readline(MAX_LINE + 1):
                if len(line) > MAX_LINE or not line.endswith(b"\n"):
                    break
                try:
                    request = json.loads(line.decode("utf-8"))
                    if not isinstance(request, dict) or not isinstance(request.get("op"), str):
                        break
                    if not isinstance(request.get("id"), str) or str(uuid.UUID(request["id"])) != request["id"].lower():
                        break
                except (ValueError, RecursionError):
                    break
                with self.lock:
                    if not self.dispatch(request):
                        return
                del line, request
        finally:
            self.cancelled.set()
            if self.worker:
                self.worker.join(timeout=1.5)


def main():
    """Reserve stdout for IPC and keep all library logs off the pipe and disk."""
    multiprocessing.freeze_support()
    os.umask(0o077)
    with os.fdopen(os.dup(sys.stdout.fileno()), "wb") as channel:
        with open(os.devnull, "wb") as sink:
            os.dup2(sink.fileno(), sys.stdout.fileno())
            os.dup2(sink.fileno(), sys.stderr.fileno())
        Bridge(channel).serve(sys.stdin.buffer)


if __name__ == "__main__":
    main()
