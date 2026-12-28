"""Isolated transport tests, using real Reticulum and LXMF over loopback."""

import base64
from collections import deque
import hashlib
import io
import json
import os
from pathlib import Path
import select
import socket
import struct
import subprocess
import sys
import tempfile
import threading
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch
import uuid
import LXMF
import RNS
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from RNS.vendor import umsgpack
import engine
from firmware_bundle import CONTEXT, digest
from test_firmware import FIRMWARE
from test_firmware_bundle import synthetic_image
from test_neighbours import NEIGHBOURS


def frame(**overrides):
    """Build a message-like object for exercising the inbound trust boundary."""
    fields = dict(signature_validated=True, destination_hash=b"local", source_hash=b"node",
                  fields={0xFB: b"rgfw", 0xFC: b"\x12\x01\x00"})
    return SimpleNamespace(**(fields | overrides))


class TransportTests(unittest.TestCase):
    """Check configuration, cancellation and radio input without any interfaces."""

    def setUp(self):
        """Construct only the per-session message queue for the transport tests."""
        self.session = engine.Session.__new__(engine.Session)
        self.session.local = SimpleNamespace(hash=b"local")
        self.session.node = SimpleNamespace(hash=b"node")
        self.session.arrived = threading.Condition()
        self.session.pending_telemetry = None
        self.session.replies = deque(maxlen=32)
        self.session.cancelled = threading.Event()
        self.session.progress = lambda **fields: None

    def test_telemetry_route_at_send(self):
        """A new route at receive time must not replace the request path or invalidate a reply."""
        for route in (dict(connection="tcp", hops=2), dict(connection="unknown", hops=0), KeyError()):
            with self.subTest(route=route):
                self.session.last_telemetry = {}
                snapshot = Mock(side_effect=[route, dict(connection="lora", hops=1)])
                self.session.route_snapshot = snapshot

                def send():
                    """Complete the simulated exchange after the outgoing route lookup."""
                    snapshot.assert_called_once_with()
                    self.session.pending_telemetry.result = {"telemetry": {"52": 4}}

                self.session._packet = Mock(return_value=SimpleNamespace(timestamp=100, send=send))
                result = self.session.read_telemetry()
                snapshot.assert_called_once_with()
                self.assertEqual(result["telemetry"], {"52": 4})
                self.assertEqual(result.get("route"), route if isinstance(route, dict) and route["hops"] else None)

    def test_inbound_validation(self):
        """Reject foreign, unauthenticated, malformed and oversized replies."""
        for message in (
            frame(signature_validated=False), frame(destination_hash=b"other"), frame(source_hash=b"other"),
            frame(fields=[]), frame(fields={0xFB: b"test", 0xFC: b"data"}),
            frame(fields={0xFB: b"rgfw", 0xFC: b"\x12\x01", 0x02: b"telemetry"}),
            frame(fields={0xFB: b"rgfw", 0xFC: b"x" * 276}),
            frame(fields={0xFB: b"rgfw", 0xFC: ""}), frame(fields={0xFB: b"rgfw", 0xFC: b""}),
        ):
            self.session.receive(message)
        self.assertFalse(self.session.replies)
        self.session.receive(frame())
        self.assertEqual(self.session.replies[0][1], b"\x12\x01\x00")

    def test_retry_filter_and_timeout(self):
        """Ignore old pages and unmatched operations, keeping retries bounded."""
        self.session.receive(frame())
        with patch.object(engine, "REPLY_WINDOWS", (0.01, 0.01)), patch.object(
            self.session, "request_path"
        ), patch.object(self.session, "announce"), patch.object(self.session, "transmit") as transmit:
            with self.assertRaises(TimeoutError):
                self.session.ask(b"\x08\x01", 0x12)
            self.assertEqual(transmit.call_count, 2)
            transmit.side_effect = lambda _: self.session.receive(frame())
            with self.assertRaises(TimeoutError):
                self.session.ask(b"\x08\x01", 0x10)
            with self.assertRaises(TimeoutError):
                self.session.ask(b"\x08\x02", 0x12, accepts=lambda reply: reply[1] == 2)

    def test_cancellation(self):
        """Only explicit rollback traffic may continue after cancellation."""
        self.session.cancelled.set()
        with patch.object(self.session, "transmit", side_effect=lambda _: self.session.receive(frame())) as send:
            with self.assertRaises(InterruptedError):
                self.session.ask(b"\x08\x01", 0x12)
            send.assert_not_called()
            self.assertEqual(self.session.ask(b"\x08\x01", 0x12, allow_cancel=True), b"\x12\x01\x00")

    def test_path_progress_and_deadlines(self):
        """Distinguish a missing announce, missing route and lost TCP connection without real waits."""
        address = os.urandom(16).hex()
        self.session.tcp = True
        for known, online, seconds, status, failure in (
            (False, True, 120, "TCP connected · Waiting for LXMF announce", "No announce"),
            (True, True, 120, "Node identity known", "no current route"),
            (False, False, 120, "TCP disconnected", "TCP disconnected"),
        ):
            with self.subTest(known=known, online=online):
                events = []
                self.session.last_path = {}
                clock = SimpleNamespace(now=0)
                timer = SimpleNamespace(monotonic=lambda: clock.now)
                interface = SimpleNamespace(online=online)
                with (
                    patch.object(engine, "time", timer),
                    patch.object(engine, "TCPClientInterface", SimpleNamespace),
                    patch.object(RNS.Transport, "interfaces", [interface]),
                    patch.object(RNS.Identity, "recall", return_value=object() if known else None),
                    patch.object(RNS.Transport, "has_path", return_value=False),
                    patch.object(self.session, "announce"),
                    patch.object(RNS.Transport, "request_path") as request,
                    patch.object(self.session.cancelled, "wait", side_effect=lambda dt: setattr(clock, "now", clock.now + dt)),
                ):
                    with self.assertRaisesRegex(engine.EngineError, failure):
                        self.session.select(address, self.session.cancelled, lambda message: events.append(message))
                self.assertEqual(clock.now, seconds)
                self.assertIn(status, events[0])
                self.assertIn(f"{seconds - 5} / {seconds} s", events[-1])
                self.assertEqual(len(events), seconds // 5)
                self.assertEqual(request.call_count, 8)

    def test_configs(self):
        """Keep host and serial values from injecting additional RNS settings."""
        servers = [{"host": "127.0.0.1", "port": "4321"}, {"host": "example.org", "port": "1234"}]
        config = engine.tcp_interfaces(servers)
        self.assertEqual(config.count("TCPClientInterface"), 2)
        for host, port in (("bad\nother = true", "1"), ("localhost", "1\n"), ("localhost", "65536")):
            with self.assertRaises(engine.EngineError):
                engine.tcp_interfaces([{"host": host, "port": port}])
        radio = dict(usb="/dev/cu.test", usbFreq="915.125001", usbBW="31.25 kHz",
                     usbSF="SF9", usbCR="4/5", usbPower="14")
        with patch.object(Path, "is_char_device", return_value=True):
            config = engine.usb_interface(radio)
            self.assertIn("frequency = 915125001", config)
            self.assertIn("bandwidth = 31250", config)
            with self.assertRaises(engine.EngineError):
                engine.usb_interface(radio | dict(usb="/dev/cu.test\noption = true"))

    def test_bounded_input(self):
        """Do not echo malformed requests or the delivery identity."""
        output = io.BytesIO()
        bridge = engine.Bridge(output)
        bridge.serve(io.BytesIO(b"x" * (engine.MAX_LINE + 5)))
        self.assertEqual(output.getvalue(), b"")
        request = dict(id=str(uuid.uuid4()), op="start", identity="undecodable")
        bridge.serve(io.BytesIO(json.dumps(request).encode() + b"\n"))
        self.assertEqual(json.loads(output.getvalue())["event"], "error")
        self.assertNotIn(b"undecodable", output.getvalue())


class RestartTests(unittest.TestCase):
    """Drive the real status polling loop with a deterministic clock and simulated routes."""

    def setUp(self):
        """Use an isolated session with no interfaces, timers or real destinations."""
        self.now = 0.0
        self.direct = SimpleNamespace(online=True, socket=object())
        self.session = engine.Session.__new__(engine.Session)
        self.session.tcp = True
        self.session.local = SimpleNamespace(hash=b"local")
        self.session.node = SimpleNamespace(hash=b"node")
        self.session.replies = deque()
        self.session.arrived = threading.Condition()
        self.session.cancelled = threading.Event()
        self.session.router = Mock()
        self.session.progress = Mock()
        self.session.announce = Mock()
        self.session.request_path = Mock()
        self.sent = []
        self.session.transmit = lambda packet: self.sent.append((self.now, packet))
        self.enterContext(patch.object(engine, "time", SimpleNamespace(monotonic=lambda: self.now)))
        self.enterContext(patch.object(engine, "TCPClientInterface", SimpleNamespace))
        self.hops = self.enterContext(patch.object(RNS.Transport, "hops_to", return_value=1))
        self.enterContext(patch.object(RNS.Transport, "next_hop_interface", return_value=self.direct))
        self.enterContext(patch.object(self.session.arrived, "wait", side_effect=self.advance))

    def advance(self, seconds):
        """Move time forward without sleeping or holding an actual socket."""
        self.now += seconds

    def test_direct_reconnect(self):
        """Skip offline checks, retry on a new socket and ignore a retired ticket."""
        self.direct.online = False

        def tick(seconds):
            """Reconnect twice, with a stale packet arriving on the first connection."""
            self.advance(seconds)
            if self.now == 3.5:
                self.direct.online = True
            if self.now == 4:
                self.session.replies.append((self.now, b"\x10old"))
            if self.now == 6:
                self.direct.socket = object()
            if self.now == 6.25:
                self.session.replies.append((self.now, b"\x10new"))

        self.session.arrived.wait.side_effect = tick
        result = self.session.ask(b"\x03", 0x10, restarting=True, accepts=lambda reply: reply.endswith(b"new"))
        self.assertEqual(result, b"\x10new")
        self.assertEqual(self.sent, [(3.5, b"\x03"), (5.5, b"\x03"), (6, b"\x03")])
        self.assertEqual(self.session.router.announce.call_count, 2)
        self.session.router.announce.assert_called_with(b"local", attached_interface=self.direct)
        self.session.request_path.assert_not_called()
        messages = [event.kwargs["message"] for event in self.session.progress.call_args_list]
        self.assertIn("Waiting for TCP", messages[0])
        self.assertIn("signed status", messages[-1])

    def test_relay_and_radio_pacing(self):
        """Keep the original retry windows for multi-hop TCP and non-TCP paths."""
        for tcp, hops in ((True, 2), (False, 1)):
            with self.subTest(tcp=tcp, hops=hops):
                self.now = 0
                self.sent.clear()
                self.session.tcp = tcp
                self.hops.return_value = hops
                with self.assertRaises(TimeoutError):
                    self.session.ask(b"\x03", 0x10, restarting=True)
                self.assertEqual([at for at, _ in self.sent], [0, 15, 45, 105, 195])
                self.assertEqual(self.now, 300)
                self.session.router.announce.assert_not_called()

    def test_direct_backoff_and_cancel(self):
        """Bound polling, never repeat a write, and stop promptly when cancelled."""
        with self.assertRaises(TimeoutError):
            self.session.ask(b"\x03", 0x10, restarting=True)
        expected = [*range(0, 60, 2), *range(60, 120, 5), *range(120, 300, 10)]
        self.assertEqual(self.sent, [(at, b"\x03") for at in expected])
        self.assertEqual(self.now, 300)
        self.assertEqual(self.session.request_path.call_count, 4)
        self.sent.clear()
        self.session.arrived.wait.side_effect = lambda _: self.session.cancelled.set()
        with self.assertRaises(InterruptedError):
            self.session.ask(b"\x03", 0x10, restarting=True)
        self.assertEqual(len(self.sent), 1)


def listener(port):
    """Keep test listeners off the LAN and all other networks."""
    return ("[[Test]]\ntype = TCPServerInterface\nenabled = Yes\n"
            f"listen_ip = 127.0.0.1\nlisten_port = {port}\n")


class Peer:
    """A minimal settings and telemetry responder with an ephemeral LXMF address."""

    def __init__(self, path, interface):
        """Create a fresh node with a single loopback interface."""
        path.mkdir()
        (path / "config").write_text("[reticulum]\nshare_instance = No\nenable_transport = No\n[interfaces]\n" + interface)
        self.runtime = RNS.Reticulum(configdir=str(path), loglevel=RNS.LOG_NONE)
        self.identity = RNS.Identity()
        self.router = LXMF.LXMRouter(identity=self.identity, storagepath=str(path), autopeer=False)
        self.local = self.router.register_delivery_identity(self.identity, display_name="Test ridge")
        self.router.register_delivery_callback(self.handle)
        self.state = 0
        self.change = bytes(4)
        self.ticket = os.urandom(4)
        self.name = b"Test"

    def handle(self, message):
        """Reply to authenticated requests, deliberately paging reads one field at a time."""
        if not message.signature_validated or message.destination_hash != self.local.hash:
            return
        match message.fields:
            case {0xFB: b"rgnb", 0xFC: b"\x01\x00"} if len(message.fields) == 2:
                self.reply(message, {0xFB: b"rgnb", 0xFC: NEIGHBOURS["direct"]})
                return
            case {0x09: [{0x01: [float(since), False]}]} if len(message.fields) == 1 and 0 <= message.timestamp - since < 1:
                counters = {n: 100 + n for n in range(59, 72)}
                values = {3: 3980, 4: 513, 11: -17, 44: 3, 48: 0x02000A, 50: 1, 51: 0, 52: 3,
                          53: 12, 54: 0, 55: 1, 56: 128, 57: 200, 58: 6, **counters}
                sensors = {1: int(message.timestamp), 4: [83, False, None], 255: [["rgnode", [values, None]]]}
                self.reply(message, {0x02: umsgpack.packb(sensors)})
                return
        if message.fields.get(0xFB) != b"rgfw":
            return
        data = message.fields.get(0xFC)
        if not isinstance(data, bytes) or len(data) not in range(1, 276):
            return
        reply = self.command(data)
        if reply is not None:
            self.reply(message, {0xFB: b"rgfw", 0xFC: reply})
            if data[0] == 9:
                threading.Timer(1, self.disconnect).start()

    def command(self, data):
        """Answer settings commands and expose the test image for a read-only check."""
        if data == FIRMWARE["info"]:
            return FIRMWARE["original"]
        if data[0] == 8:
            if len(data) < 2:
                return
            value = bytes([len(self.name)]) + self.name if data[1] == 1 else b"\xff"
            reply = bytes([0x12, data[1]]) + value
        else:
            if data[0] not in (3, 9, 10) or (data[0] != 3 and (len(data) < 9 or data[-4:] != self.ticket)):
                return
            if data[0] == 9:
                self.change = hashlib.sha256(data[3:-4]).digest()[:4]
                self.name = data[5:-4]
                self.state = 9
            elif data[0] == 3 and self.state == 9:
                self.state = 10
            elif data[0] == 10 and self.state == 10 and data[1:5] == self.change:
                self.state = 0
                self.change = bytes(4)
            self.ticket = os.urandom(4)
            reply = struct.pack(">BBBBI4sHH4s", 0x10, self.state, 0, 0, 1, self.change, 15, 0, self.ticket)
        return reply

    def reply(self, message, fields):
        """Sign a single reply for the requester on the isolated TCP connection."""
        target = RNS.Destination(RNS.Identity.recall(message.source_hash),
                                 RNS.Destination.OUT, RNS.Destination.SINGLE, "lxmf", "delivery")
        outgoing = LXMF.LXMessage(target, self.local, fields=fields, desired_method=LXMF.LXMessage.OPPORTUNISTIC)
        outgoing.pack()
        outgoing.send()

    @staticmethod
    def disconnect():
        """Simulate the board dropping its client after acknowledging a settings change."""
        for interface in list(RNS.Transport.interfaces):
            if getattr(interface, "parent_interface", None) and interface.online:
                interface.socket.shutdown(socket.SHUT_RDWR)


class FirmwarePeer(Peer):
    """Receive full-size pieces and run a simulated trial on a node behind a TCP relay."""

    aspect_filter = "lxmf.delivery"
    base = synthetic_image(b"before" * 100)
    target = synthetic_image(b"".join(digest(bytes([i])) for i in range(24)))
    status = "start"

    def received_announce(self, destination_hash, announced_identity, app_data):
        """Publish the board once the return path through the relay is ready."""
        if destination_hash != self.local.hash:
            self.router.announce(self.local.hash)

    def command(self, data):
        """Use the wire fixtures with the actual manifest ID and synthetic image metadata."""
        if data == FIRMWARE["info"]:
            updated = self.status in ("trial", "confirmed")
            image = self.target if updated else self.base
            info = FIRMWARE["installed" if updated else "original"]
            return info[:3] + struct.pack(">I", len(image)) + digest(image)[:8] + info[15:]
        if self.status == "start" and data[0] == 1 and data[9:13] == FIRMWARE["start"][-4:]:
            manifest = data[13:]
            if struct.unpack(">HH", data[5:9]) != (len(manifest), 0) or data[1:5] != digest(manifest)[:4]:
                return
            body, _, _ = umsgpack.unpackb(manifest)
            self.block_hash = umsgpack.unpackb(body)[13]
            self.pieces = {}
            self.change = data[1:5]
            self.status = "receiving"
        elif self.status == "receiving" and data[0] in (2, 0x82) and data[1:7] == self.change + bytes(2):
            self.pieces[data[7]] = data[8:]
            if data[0] == 2:
                return
            if digest(b"".join(self.pieces[i] for i in sorted(self.pieces)))[:16] != self.block_hash:
                return
            self.status = "ready"
        elif self.status == "ready" and data == b"\x04" + self.change + FIRMWARE["activate"][5:]:
            self.status = "trial"
        elif self.status == "trial" and data == b"\x05" + self.change + FIRMWARE["confirm"][5:]:
            self.status = "confirmed"
            self.change = bytes(4)
        elif data != FIRMWARE["status"]:
            return
        status = FIRMWARE[self.status]
        return status[:8] + self.change + status[12:]


class LoopbackTests(unittest.TestCase):
    """Exchange real signed packets between isolated Python processes."""

    def launch(self, *args, cwd=None):
        """Start a child with unbuffered pipes and always release its network resources."""
        process = subprocess.Popen(args, cwd=cwd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0)
        self.addCleanup(self.close, process)
        return process

    @staticmethod
    def close(process):
        """Let RNS exit normally after EOF, bounding teardown on failure."""
        process.stdin.close()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
        process.stdout.close()

    def line(self, process, timeout=30):
        """Wait for a complete line without hanging the suite on a failed connection."""
        self.assertTrue(select.select([process.stdout], [], [], timeout)[0], "Timed out waiting for child")
        result = process.stdout.readline()
        self.assertTrue(result, "Child exited before responding")
        return result

    def request(self, operation, *, identifier=None, **fields):
        """Collect all progress events and the final reply for one request."""
        identifier = identifier or str(uuid.uuid4())
        request = dict(id=identifier, op=operation, **fields)
        self.client.stdin.write(json.dumps(request).encode() + b"\n")
        events = []
        while True:
            event = json.loads(self.line(self.client))
            self.assertEqual(event["id"], identifier)
            self.assertNotEqual(event["event"], "error", event.get("message"))
            events.append(event)
            if event["event"] == "done":
                return events

    def test_shared_instance_attachment(self):
        """Attach to a real isolated RNS daemon on dedicated loopback ports."""
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        root = Path(directory.name)
        with socket.socket() as shared, socket.socket() as control:
            shared.bind(("127.0.0.1", 0))
            control.bind(("127.0.0.1", 0))
            port, rpc = shared.getsockname()[1], control.getsockname()[1]
        (root / "config").write_text(
            "[reticulum]\nshare_instance = Yes\nshared_instance_type = tcp\n"
            f"shared_instance_port = {port}\ninstance_control_port = {rpc}\n[interfaces]\n"
        )
        daemon = self.launch(sys.executable, __file__, "--daemon", cwd=root)
        self.assertEqual(self.line(daemon).strip(), b"ready")
        storage = root / "client"
        storage.mkdir()
        self.client = self.launch(sys.executable, __file__, "--attached", str(port), cwd=storage)
        identity = RNS.Identity()
        start = self.request("start", storage=str(storage), link={"mode": "Local instance"},
                             identity=base64.b64encode(identity.get_private_key()).decode())
        self.assertEqual(start[-1]["address"], RNS.Destination.hash(identity, "lxmf", "delivery").hex())

        # A stale or wrong address will never resolve on this isolated daemon.
        identifier = str(uuid.uuid4())
        command = dict(id=identifier, op="read", keys=["name"], node=os.urandom(16).hex())
        self.client.stdin.write(json.dumps(command).encode() + b"\n")
        self.assertEqual(json.loads(self.line(self.client))["event"], "progress")
        self.client.stdin.write(json.dumps(dict(id=identifier, op="cancel")).encode() + b"\n")
        while (event := json.loads(self.line(self.client, timeout=3)))["event"] == "progress":
            continue
        self.assertEqual(event["id"], identifier)
        self.assertEqual(event["event"], "error")
        self.assertIn("cancelled", event["message"])

    def test_firmware_through_relay(self):
        """Check and install through a real two-hop path with ephemeral release and LXMF identities."""
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        (root / "config").write_text(
            "[reticulum]\nshare_instance = No\nenable_transport = Yes\n[interfaces]\n" + listener(port)
        )
        relay = self.launch(sys.executable, __file__, "--relay", cwd=root)
        self.assertEqual(self.line(relay).strip(), b"ready")
        node = self.launch(sys.executable, __file__, "--firmware-peer", str(root / "peer"), str(port))
        address = self.line(node).strip().decode()
        storage = root / "client"
        storage.mkdir()
        self.client = self.launch(sys.executable, __file__, "--client", cwd=storage)
        link = {"mode": "TCP servers", "servers": [{"host": "127.0.0.1", "port": str(port)}]}
        self.request("start", storage=str(storage), link=link,
                     identity=base64.b64encode(RNS.Identity().get_private_key()).decode())
        route = self.request("firmwareInfo", node=address)[-1]["firmware"]["route"]
        self.assertEqual(route, {"connection": "tcp", "hops": 2})

        base, target = FirmwarePeer.base, FirmwarePeer.target
        identifier = str(uuid.uuid4())
        folder = storage / ("firmware-" + identifier)
        folder.mkdir()
        (folder / "base.bin").write_bytes(base)
        (folder / "new.bin").write_bytes(target)
        patch = self.request("firmwarePrepare", identifier=identifier, node=address, board="heltec_v4",
                             sourceDigest=digest(base).hex(), targetDigest=digest(target).hex(),
                             tag="v2.0.11", sequence=2)[-1]["patch"]
        self.assertTrue(256 < patch["payloadSize"] <= 4096)
        body = umsgpack.packb({
            1: 1, 2: 2, 3: "heltec_v4", 4: "v2.0.11", 5: len(target), 6: digest(target),
            7: len(base), 8: digest(base), 9: 1, 10: patch["payloadSize"], 11: patch["patchSize"],
            12: 4096, 13: base64.b64decode(patch["blocks"]),
        })
        key = Ed25519PrivateKey.generate()
        events = self.request("firmwareInstall", node=address, reviewedRoute=route, radioPacing=False,
                              publicKey=base64.b64encode(key.public_key().public_bytes_raw()).decode(),
                              signature=base64.b64encode(key.sign(CONTEXT + digest(body))).decode())
        self.assertTrue(any(event.get("fraction") == 1 for event in events))
        installed = self.request("firmwareInfo", node=address)[-1]["firmware"]
        self.assertEqual(installed["imageHash"], digest(target)[:8].hex())
        self.assertEqual(installed["route"], route)
        # A signed neighbour request uses its own type, independent of the preceding firmware exchange.
        page = self.request("neighbours", node=address, table="direct", offset=0)
        self.assertEqual([event["step"] for event in page if "step" in event], [1])
        self.assertEqual(page[-1]["neighbours"]["entries"][0]["device"], "02" * 16)

    def test_signed_pages_and_trial(self):
        """Use generated keys and a real TCP client to verify read, change and confirmation."""
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        root = Path(directory.name)
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        offline = socket.socket()
        self.addCleanup(offline.close)
        offline.bind(("127.0.0.1", 0))
        node = self.launch(sys.executable, __file__, "--peer", str(root / "peer"), str(port))
        address = self.line(node).strip().decode()
        self.assertRegex(address, r"^[0-9a-f]{32}$")
        identity = RNS.Identity()
        secret = identity.get_private_key()
        link = {"mode": "TCP servers", "servers": [
            {"host": "127.0.0.1", "port": str(offline.getsockname()[1])},
            {"host": "127.0.0.1", "port": str(port)},
        ]}
        storage = root / "client"
        storage.mkdir()
        self.client = self.launch(sys.executable, __file__, "--client", cwd=storage)
        start = self.request("start", storage=str(storage), identity=base64.b64encode(secret).decode(), link=link)
        self.assertEqual(start[-1]["address"], RNS.Destination.hash(identity, "lxmf", "delivery").hex())
        # A connected server can still be missing an announce for the selected address.
        identifier = str(uuid.uuid4())
        command = dict(id=identifier, op="read", keys=["name"], node=os.urandom(16).hex())
        self.client.stdin.write(json.dumps(command).encode() + b"\n")
        while True:
            event = json.loads(self.line(self.client))
            self.assertEqual(event["event"], "progress")
            if "TCP" in event["message"]:
                self.assertIn("TCP connected · Waiting for LXMF announce", event["message"])
                break
        self.client.stdin.write(json.dumps(dict(id=identifier, op="cancel")).encode() + b"\n")
        while (event := json.loads(self.line(self.client, timeout=3)))["event"] == "progress":
            continue
        self.assertIn("cancelled", event["message"])

        sample = self.request("telemetry", node=address)
        self.assertEqual([event["step"] for event in sample if "step" in event], [1])
        self.assertEqual(sample[-1]["telemetry"], {
            "3": 3980, "4": 513, "11": -17, "44": 3, "48": 0x02000A,
            "50": 1, "51": 0, "52": 3, "53": 12, "54": 0, "55": 1, "56": 128, "57": 200, "58": 6,
            **{str(n): 100 + n for n in range(59, 72)},
        })
        self.assertEqual(sample[-1]["route"], {"connection": "tcp", "hops": 1})
        self.assertEqual(sample[-1]["batteryPercent"], 83)
        self.assertGreater(sample[-1]["duration"], 0)
        info = self.request("firmwareInfo", node=address)[-1]["firmware"]
        self.assertEqual(info["route"], {"connection": "tcp", "hops": 1})
        pages = self.request("read", node=address, keys=["name", "wifi"])
        self.assertEqual(pages[-1]["values"], {"name": "Test"})
        self.assertRegex(pages[-1]["nodeIdentity"], r"^[0-9a-f]{32}$")
        self.assertNotEqual(pages[-1]["nodeIdentity"], address)
        identity_hash = pages[-1]["nodeIdentity"]
        labels = self.request("neighbourNames", keys=[identity_hash])
        self.assertEqual(labels[-1]["values"], {identity_hash: "Test ridge"})
        self.assertEqual(pages[-2]["unsupported"], ["wifi"])
        trial = self.request("set", node=address, values={"name": "Updated"})
        self.assertEqual(trial[-1]["values"], {"name": "Updated"})
        self.assertEqual([event["step"] for event in trial if "step" in event], [0, 0, 1, 2, 3])
        self.assertTrue(any("TCP connected" in event.get("message", "") for event in trial))
        self.client.stdin.close()
        self.assertEqual(self.client.wait(timeout=10), 0)
        for file in storage.rglob("*"):
            if file.is_file():
                data = file.read_bytes()
                self.assertFalse(secret in data or base64.b64encode(secret) in data)


if __name__ == "__main__":
    if sys.argv[1:] == ["--daemon"]:
        runtime = RNS.Reticulum(configdir=str(Path.cwd()), loglevel=RNS.LOG_NONE)
        print("ready" if runtime.is_shared_instance else "failed", flush=True)
        sys.stdin.buffer.read()
    elif len(sys.argv) == 3 and sys.argv[1] == "--attached":
        options = f"shared_instance_type = tcp\nshared_instance_port = {int(sys.argv[2])}\n"
        with patch.object(engine, "shared_options", return_value=options):
            engine.main()
    elif sys.argv[1:] in (["--client"], ["--relay"]) or (
        len(sys.argv) == 4 and sys.argv[1] in ("--peer", "--firmware-peer")
    ):
        # Isolated loopback peers only. Avoid the network's expensive first announce.
        RNS.Transport.DESTINATION_COST = RNS.Transport.DESTINATION_VALUE = 2
        if sys.argv[1:] == ["--client"]:
            engine.main()
        elif sys.argv[1:] == ["--relay"]:
            runtime = RNS.Reticulum(configdir=str(Path.cwd()), loglevel=RNS.LOG_NONE)
            print("ready" if runtime.transport_enabled() else "failed", flush=True)
            sys.stdin.buffer.read()
        else:
            if sys.argv[1] == "--firmware-peer":
                interface = engine.tcp_interfaces([{"host": "127.0.0.1", "port": sys.argv[3]}])
                peer = FirmwarePeer(Path(sys.argv[2]), interface)
                RNS.Transport.register_announce_handler(peer)
            else:
                peer = Peer(Path(sys.argv[2]), listener(int(sys.argv[3])))
            print(peer.local.hash.hex(), flush=True)
            sys.stdin.buffer.read()
    else:
        unittest.main()
