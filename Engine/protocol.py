"""RGNode configuration over authenticated LXMF custom fields.

The framing and setting IDs follow the published RGNode protocol:
https://github.com/lucamartinetti/RGNode/blob/main/FIRMWARE_UPDATE.md

The transport owns recipient selection, authentication, retries and timeouts.
All values entering or leaving this module use the editor's names and units.
"""

from __future__ import annotations

import hashlib
import re
import struct
import time
from collections.abc import Callable
from dataclasses import dataclass
from decimal import Decimal
from typing import Protocol

MAX_DATA = 275
MAX_VALUES = MAX_DATA - 7
REQUEST_STATUS = 0x03
READ, SET, CONFIRM, CANCEL = 0x08, 0x09, 0x0A, 0x0B
STATUS, SETTINGS = 0x10, 0x12
RESTARTING, TRIAL = 9, 10
REVERTED = 0x08
OLD_TICKET = 18
# A settings trial temporarily hides the firmware receiver's state. An
# unfinished download or a previously failed update can still be present.
AVAILABLE_STATES = frozenset({0, 1, 2, 3, 5, 8})


class ProtocolError(Exception):
    """A user-readable failure that never contains credentials or decoded input."""


class Exchange(Protocol):
    """One bounded exchange of authenticated RGNode application messages."""

    def __call__(
        self, data: bytes, expected: int, *, restarting: bool = False,
        allow_cancel: bool = False, accepts: Callable[[bytes], bool] | None = None,
    ) -> bytes:
        """Wait for a matching signed answer, allowing rollback after interruption."""
        ...


@dataclass(frozen=True)
class Field:
    """Wire size, range, labels and user-facing units of one setting."""

    code: int
    width: int = 1
    low: int = 0
    high: int = 1
    scale: int = 1
    choices: tuple[str, ...] = ()
    kind: str = "number"


def switch(code: int) -> Field:
    """Translate a one-byte option using the same labels as the editor."""
    return Field(code, choices=("Disabled", "Enabled"))


def text(code: int, size: int = 32) -> Field:
    """Describe a variable-length UTF-8 field with a byte limit."""
    return Field(code, size, kind="text")


BANDWIDTHS = {
    "7.8 kHz": 7800, "10.4 kHz": 10400, "15.6 kHz": 15600, "20.8 kHz": 20800,
    "31.25 kHz": 31250, "41.7 kHz": 41700, "62.5 kHz": 62500,
    "125 kHz": 125000, "250 kHz": 250000, "500 kHz": 500000,
}


def _schema() -> dict[str, Field]:
    """Build the public setting map, excluding firmware authorization controls."""
    settings = {
        "name": text(0x01), "wifi": switch(0x02), "ssid": text(0x03),
        "wifiPassword": Field(0x04, 32, kind="secret"),
        "eth": switch(0x05), "ble": switch(0x06),
    }
    for i in range(4):
        base = 0x10 + 3 * i
        settings[f"peer{i}"] = switch(base)
        settings[f"host{i}"] = text(base + 1, 63)
        settings[f"port{i}"] = Field(base + 2, 2, 1, 65535)
    settings.update({
        "tcp": switch(0x20), "tcpPort": Field(0x21, 2, 1, 65535),
        "mdns": switch(0x22), "hostname": text(0x23), "probe": switch(0x24),
        "freq": Field(0x30, 4, 137_000_000, 1_020_000_000, scale=1_000_000),
        "bw": Field(0x31, 4, kind="bandwidth"),
        "sf": Field(0x32, 1, 5, 12, choices=tuple(f"SF{n}" for n in range(5, 13))),
        "cr": Field(0x33, 1, 5, 8, choices=tuple(f"4/{n}" for n in range(5, 9))),
        "tx": Field(0x34, 1, 2, 30),
        "air15": Field(0x35, 1, 0, 250, scale=10),
        "air60": Field(0x36, 1, 0, 250, scale=10),
        "airTransit": Field(0x37, 1, 0, 250, scale=10),
        "announces": Field(0x38, 1, 0, 2, choices=("All", "Exclude backbones", "None")),
        "ifac": switch(0x40), "network": text(0x41),
        "passphrase": Field(0x42, 32, kind="secret"),
        "advert": switch(0x50),
        "lat": Field(0x51, 4, -90_000_000, 90_000_000, scale=1_000_000),
        "lon": Field(0x52, 4, -180_000_000, 180_000_000, scale=1_000_000),
        "jitter": switch(0x53), "publish": switch(0x54),
        "telemetry": switch(0x60), "interval": Field(0x61, 1, 0, 24),
        **{f"requester{i+1}": Field(0x62 + i, 16, kind="address") for i in range(4)},
        "telemetry_neighbours": switch(0x66),
        "blank": Field(0x70, 1, 0, 255),
        "rotate": Field(0x71, 1, 0, 3, choices=("0°", "90°", "180°", "270°")),
        "guard": switch(0x78),
        "sleep": Field(0x79, 2, 2500, 4500, scale=1000),
        "wake": Field(0x7A, 2, 2500, 4500, scale=1000),
        "check": Field(0x7B, 2, 1, 999),
    })
    return settings


FIELDS = _schema()
NAMES = {spec.code: key for key, spec in FIELDS.items()}


def _check_text(key: str, raw: bytes) -> None:
    """Reject controls, overlong strings and forbidden host names."""
    if len(raw) > FIELDS[key].width or any(n < 32 or n == 127 for n in raw):
        raise ProtocolError(f"Invalid text for {key}.")
    if key == "hostname" and raw and not re.fullmatch(rb"[a-z0-9](?:[a-z0-9-]*[a-z0-9])?", raw):
        raise ProtocolError("Invalid mDNS hostname.")


def encode(key: str, value: str) -> bytes:
    """Validate an editor value and return its raw bytes, excluding the TLV header."""
    if not isinstance(key, str) or key not in FIELDS or not isinstance(value, str):
        raise ProtocolError("Unknown setting or invalid value type.")
    spec = FIELDS[key]
    if spec.kind in {"text", "secret"}:
        if key == "name" and not value.strip():
            raise ProtocolError("Enter a node name.")
        try:
            raw = value.encode("utf-8")
        except UnicodeError:
            raise ProtocolError(f"Invalid text for {key}.") from None
        _check_text(key, raw)
        return raw
    if spec.kind == "address":
        if value and not re.fullmatch(r"[a-fA-F0-9]{32}", value):
            raise ProtocolError(f"Invalid LXMF address for {key}.")
        # RGNode stores an absent requester as a zero-filled address.
        return bytes.fromhex(value) if value != "0" * 32 else b""
    if spec.kind == "bandwidth":
        if value not in BANDWIDTHS:
            raise ProtocolError("Invalid LoRa bandwidth.")
        return BANDWIDTHS[value].to_bytes(4, "big")
    if spec.choices:
        if value not in spec.choices:
            raise ProtocolError(f"Invalid choice for {key}.")
        return bytes((spec.low + spec.choices.index(value),))
    pattern = r"[+-]?[0-9]+" if spec.scale == 1 else r"[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)"
    if len(value) > 24 or not re.fullmatch(pattern, value):
        raise ProtocolError(f"Invalid number for {key}.")
    scaled = Decimal(value) * spec.scale
    if scaled != scaled.to_integral_value() or not spec.low <= scaled <= spec.high:
        raise ProtocolError(f"Out of range or too many decimal places for {key}.")
    return int(scaled).to_bytes(spec.width, "big", signed=spec.low < 0)


def decode(key: str, raw: bytes) -> str:
    """Convert a bounded value to the editor's units without exposing secrets."""
    spec = FIELDS[key]
    if spec.kind == "secret":
        if raw not in (b"\x00", b"\x01"):
            raise ProtocolError("Invalid response for a protected setting.")
        return "set" if raw[0] else ""
    if spec.kind == "text":
        _check_text(key, raw)
        try:
            return raw.decode("utf-8")
        except UnicodeError:
            raise ProtocolError(f"Invalid UTF-8 for {key}.") from None
    if spec.kind == "address" and not raw:
        return ""
    if len(raw) != spec.width:
        raise ProtocolError(f"Invalid size for {key}.")
    if spec.kind == "address":
        return raw.hex() if any(raw) else ""
    n = int.from_bytes(raw, "big", signed=spec.low < 0)
    if spec.kind == "bandwidth":
        for label, hz in BANDWIDTHS.items():
            if hz == n:
                return label
        raise ProtocolError("Unknown LoRa bandwidth.")
    if not spec.low <= n <= spec.high:
        raise ProtocolError(f"Out-of-range response for {key}.")
    if spec.choices:
        return spec.choices[n - spec.low]
    if spec.scale == 1:
        return str(n)
    # Decimal formatting preserves every supported Hz, microdegree and mV.
    precision = len(str(spec.scale)) - 1
    if key == "freq" and n % 1000 == 0:
        precision = 3
    return f"{Decimal(n) / spec.scale:.{precision}f}"


def pack(values: dict[str, str]) -> bytes:
    """Serialize a single atomic settings transaction in explicit wire order."""
    if not isinstance(values, dict):
        raise ProtocolError("Invalid change list.")
    _validate_keys(values)
    body = bytearray()
    for key in sorted(values, key=lambda item: FIELDS[item].code):
        raw = encode(key, values[key])
        body.extend((FIELDS[key].code, len(raw)))
        body.extend(raw)
    if len(body) > MAX_VALUES:
        raise ProtocolError("Send fewer changes at once. The limit is 268 bytes.")
    return bytes(body)


def _validate_keys(keys: list[str] | dict[str, str]) -> None:
    """Bound the request and prevent duplicate or unauthorized fields."""
    if not isinstance(keys, (list, dict)) or not 1 <= len(keys) <= len(FIELDS):
        raise ProtocolError("Select one or more valid settings.")
    if any(not isinstance(key, str) or key not in FIELDS for key in keys) or len(set(keys)) != len(keys):
        raise ProtocolError("Unknown or duplicate setting.")


def _page(data: bytes, pending: list[str]) -> tuple[dict[str, str], list[str]]:
    """Parse one complete ordered prefix, distinguishing unavailable fields."""
    if not 3 <= len(data) <= MAX_DATA or data[0] != SETTINGS:
        raise ProtocolError("Invalid settings reply.")
    found = {}
    unsupported = []
    pos = 1
    for key in pending:
        if pos == len(data):
            break
        if pos + 2 > len(data) or data[pos] != FIELDS[key].code:
            raise ProtocolError("Unexpected settings reply order.")
        size = data[pos + 1]
        pos += 2
        if size == 0xFF:
            unsupported.append(key)
        elif pos + size <= len(data):
            found[key] = decode(key, data[pos:pos + size])
            pos += size
        else:
            raise ProtocolError("Truncated setting.")
    if pos != len(data):
        raise ProtocolError("Extra data after settings.")
    return found, unsupported


def read(keys: list[str] | None, ask: Exchange, progress: Callable[..., None]) -> dict[str, str]:
    """Request ordered fields, reporting each page before requesting only the rest."""
    pending = list(FIELDS) if keys is None else keys
    if not isinstance(pending, list):
        raise ProtocolError("Invalid setting list.")
    _validate_keys(pending)
    result = {}
    while pending:
        ids = bytes(FIELDS[key].code for key in pending)
        packet = ask(
            bytes([READ]) + ids, SETTINGS,
            accepts=lambda reply: len(reply) >= 2 and reply[1] == ids[0],
        )
        values, unsupported = _page(packet, pending)
        progress(values=values, unsupported=unsupported)
        result.update(values)
        pending = pending[len(values) + len(unsupported):]
    return result


@dataclass(frozen=True)
class Status:
    """Relevant fields of a signed status packet."""

    state: int
    reason: int
    flags: int
    change: bytes
    detail: int
    ticket: bytes

    @classmethod
    def parse(cls, raw: bytes) -> Status:
        """Check packet type, layout and state before using a ticket."""
        if len(raw) != 20 or raw[0] != STATUS or raw[1] > TRIAL:
            raise ProtocolError("Invalid RGNode status.")
        return cls(*struct.unpack(">xBBB4x4sH2x4s", raw))

    def check_command(self, previous_reason: int = 0) -> None:
        """Report refusals without echoing any peer-provided text."""
        # A retry after a lost reply can legitimately return OLD_TICKET.
        # Callers still need to verify the resulting state and change ID.
        if self.reason in (0, OLD_TICKET):
            return
        # A firmware failure can remain visible underneath a successful
        # settings operation. Always respect explicit settings refusals.
        if self.reason == previous_reason and self.reason in {1, 2, 3, 4, 5, 6, 7, 9, 10, 11, 12, 17}:
            return
        if self.reason == 19:
            key = NAMES.get(self.detail, f"setting {self.detail}")
            raise ProtocolError(f"The node rejected {key}. No changes were applied.")
        messages = {
            14: "The node could not save the settings.",
            15: "The node is busy or already running a trial.",
            16: "The node ran out of memory.",
        }
        raise ProtocolError(messages.get(self.reason, f"The node refused the command (reason {self.reason})."))


class _Trial:
    """One change and its reboot, readback and confirmation or cancellation."""

    def __init__(self, values: dict[str, str], ask: Exchange, progress: Callable[..., None]):
        """Validate all inputs before asking for a command ticket."""
        self.body = pack(values)
        self.change = hashlib.sha256(self.body).digest()[:4]
        self.values = values
        self.ask = ask
        self.progress = progress
        self.spent: set[bytes] = set()
        self.current: Status | None = None
        self.confirming = False

    def _exchange(
        self, command: int = REQUEST_STATUS, *, after_restart: bool = False, rollback: bool = False,
    ) -> Status:
        """Use each ticket once and discard delayed statuses carrying retired tickets."""
        payload = bytes([command])
        if command != REQUEST_STATUS:
            if self.current is None or self.current.ticket in self.spent:
                raise ProtocolError("No current command ticket.")
            self.spent.add(self.current.ticket)
            payload += (b"\x00\x00" + self.body if command == SET else self.change) + self.current.ticket
        raw = self.ask(
            payload, STATUS, restarting=after_restart, allow_cancel=rollback,
            accepts=lambda reply: len(reply) == 20 and reply[-4:] not in self.spent,
        )
        self.current = Status.parse(raw)
        return self.current

    def _await_trial(self, *, rollback: bool = False) -> Status:
        """Wait through the node's five-second restart delay and verify trial ownership."""
        status = self.current
        if status is None or status.ticket in self.spent:
            status = self._exchange(rollback=rollback)
        if status.state == RESTARTING and status.change == self.change:
            time.sleep(5)
            # A reboot always creates a fresh ticket. Ignore copies of the SET reply.
            self.spent.add(status.ticket)
            status = self._exchange(after_restart=True, rollback=rollback)
        if status.flags & REVERTED:
            raise ProtocolError("The node restored the previous settings.")
        if status.state != TRIAL or status.change != self.change:
            raise ProtocolError("The node did not report this trial. Refresh the settings.")
        return status

    def _verify(self) -> dict[str, str]:
        """Check actual wire values, including only presence for protected settings."""
        received = read(list(self.values), self.ask, lambda **_: None)
        for key, value in self.values.items():
            if FIELDS[key].kind == "secret":
                expected = "set" if value else ""
            else:
                expected = decode(key, encode(key, value))
            if received.get(key) != expected:
                raise ProtocolError(f"The node could not verify {key}.")
        return received

    def _cancel(self, reason: str) -> ProtocolError:
        """Attempt immediate rollback, even when the caller stopped the ordinary request."""
        self.progress(message="Checking the trial before cancellation…")
        try:
            if self.confirming and self.current and self.current.state == TRIAL:
                # Cancellation may have interrupted CONFIRM before transmission.
                # Only a fresh status can show whether the ticket is still valid.
                self.spent.discard(self.current.ticket)
                self._exchange(rollback=True)
            self._await_trial(rollback=True)
            status = self._exchange(CANCEL, rollback=True)
            if status.flags & REVERTED:
                return ProtocolError(f"{reason} The node restored the previous settings.")
        except (InterruptedError, TimeoutError, ProtocolError):
            if self.current and self.current.flags & REVERTED and self.current.ticket not in self.spent:
                return ProtocolError(f"{reason} The node restored the previous settings.")
        if self.confirming:
            return ProtocolError(f"{reason} Confirmation may have reached the node. Refresh the settings.")
        return ProtocolError(f"{reason} Any unconfirmed trial will revert automatically when it expires.")

    def run(self) -> dict[str, str]:
        """Send a single atomic change and confirm only after validating the rebooted node."""
        self.progress(step=0, message="Requesting a command ticket…")
        start = self._exchange()
        if start.state not in AVAILABLE_STATES:
            raise ProtocolError("The node is busy or already running a trial.")
        self.progress(step=0, message="Sending the settings for a trial…")
        try:
            reply = self._exchange(SET)
            reply.check_command(start.reason)
            if reply.state not in (RESTARTING, TRIAL) or reply.change != self.change:
                if reply.reason == OLD_TICKET:
                    raise ProtocolError("The command ticket expired. Refresh the settings.")
                raise ProtocolError("The node did not accept this trial. Refresh the settings.")
            self.progress(step=1, message="Waiting for the node to restart…")
            trial = self._await_trial()
            self.progress(step=2, message="Reading the trial settings back from the node…")
            try:
                verified = self._verify()
            except ProtocolError as error:
                raise self._cancel(str(error)) from None
            except TimeoutError:
                raise self._cancel("Reading back the settings timed out.") from None
            self.progress(step=3, message="Confirming the verified settings…")
            self.confirming = True
            final = self._exchange(CONFIRM)
            if final.flags & REVERTED:
                raise ProtocolError("The node restored the previous settings.")
            final.check_command(trial.reason)
            if final.state not in AVAILABLE_STATES:
                raise ProtocolError("The node did not confirm the changes. Refresh the settings.")
            if final.reason == OLD_TICKET:
                # The original confirmation may have succeeded before a retry.
                return self._verify()
            return verified
        except InterruptedError:
            raise self._cancel("Request cancelled.") from None
        except TimeoutError:
            if self.confirming:
                raise ProtocolError("Confirmation timed out. Refresh the settings to check the result.") from None
            raise ProtocolError(
                "The node did not respond. Any unconfirmed trial will revert automatically when it expires."
            ) from None


def apply(values: dict[str, str], ask: Exchange, progress: Callable[..., None]) -> dict[str, str]:
    """Apply one bounded trial and return only verified, secret-free editor values."""
    return _Trial(values, ask, progress).run()
