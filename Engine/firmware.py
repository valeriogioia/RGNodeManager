"""RGNode firmware transfer over one authenticated LXMF session.

The caller supplies a validated, locally signed firmware bundle. Only its
manifest and compressed payload cross the radio protocol boundary.
https://github.com/lucamartinetti/RGNode/blob/v2.0.7/FIRMWARE_UPDATE.md
"""

import hashlib
import re
import struct
import time
from dataclasses import dataclass

import protocol
from firmware_pacing import Pacing

OFFER, DATA, ACTIVATE, CONFIRM = 0x01, 0x02, 0x04, 0x05
REPORT = 0x80
REQUEST_INFO, INFO = 0x07, 0x11
IDLE, OFFERED, CHECKING, RECEIVING, BUILDING, READY, RESTARTING, TRIAL, FAILED = range(9)
BUSY_STATES = (RESTARTING, TRIAL, protocol.RESTARTING, protocol.TRIAL)
FELL_BACK, SELF_TEST = 1, 2
BLOCK, PIECE = 4096, 256
TRIAL_MINUTES = 15
ROUTE_REQUIRED = "No active Reticulum route. Check the connection and retry the same update."
REFUSALS = {
    1: "The node rejected the firmware manifest.",
    2: "The node does not trust this release key. Check Release key 1 or 2 in RGNode Setup.",
    3: "The node rejected the firmware signature.",
    4: "The node does not support this update format.",
    5: "The firmware does not match this board.",
    6: "The node requires a higher firmware sequence number.",
    7: "The node is running a different base image.",
    8: "The firmware does not fit the node’s available storage.",
    10: "The node could not build or verify the new image.",
    11: "The node’s battery is too low. Connect power before trying again.",
    12: "The node has not finished preparing this firmware.",
    13: "The node is working on a different update.",
    14: "The node could not write or read back its flash storage.",
    15: "The node is busy or is already running a trial.",
    16: "The node ran out of memory.",
    17: "The firmware self-test failed.",
    18: "The command ticket expired. Check the node before retrying.",
}


@dataclass(frozen=True)
class _Status(protocol.Status):
    """The firmware sequence and piece bitmap accompany the shared command fields."""

    sequence: int
    pieces: int
    raw: bytes

    @classmethod
    def parse(cls, raw):
        """Decode only a complete status received from the selected LXMF source."""
        common = protocol.Status.parse(raw)
        sequence, pieces = struct.unpack(">4xI6xH4x", raw)
        return cls(**vars(common), sequence=sequence, pieces=pieces, raw=raw)

    def refusal(self):
        """Map board errors to safe text without reflecting packet contents."""
        return protocol.ProtocolError(REFUSALS.get(self.reason, "The node refused the firmware update."))


def require_route(route):
    """Only an active route to this destination can carry firmware writes."""
    if route["connection"] == "unknown":
        raise protocol.ProtocolError(ROUTE_REQUIRED)


def _pause(session, seconds):
    """Keep local pacing delays interruptible."""
    if session.cancelled.wait(seconds):
        raise InterruptedError


def _read_info(session, status, require_hash):
    """Wait for background hashing only while the board can actually compute it."""
    for attempt in range(21):
        if attempt:
            _pause(session, 1)
        raw = session.ask(bytes([REQUEST_INFO]), INFO)
        if (len(raw) < 21 or raw[0] != INFO or raw[1] > 1 or raw[2] > 1
                or len(raw) != 20 + raw[19] or not re.fullmatch(rb"[A-Za-z0-9_-]{1,24}", raw[20:])):
            raise protocol.ProtocolError("Invalid RGNode firmware information.")
        size, digest, sequence = struct.unpack(">I8sI", raw[3:19])
        if not 0 < size <= 16 * 1024 * 1024 or sequence != status.sequence:
            raise protocol.ProtocolError("The running firmware changed. Check the node again.")
        if raw[1] or not require_hash:
            return dict(board=raw[20:].decode("ascii"), slot=raw[2], imageSize=size,
                        imageHash=digest.hex() if raw[1] else "", sequence=sequence,
                        state=status.state, updateID=status.change.hex(), route=session.firmware_route(),
                        radioInterval=session.firmware_radio().gap())
    raise protocol.ProtocolError("The node has not finished hashing its firmware. Check again in a minute.")


def inspect_node(session, progress):
    """Read the board and running image without offering a bundle or spending a ticket."""
    progress(message="Reading the node’s firmware information…")
    status = _Status.parse(session.ask(bytes([protocol.REQUEST_STATUS]), protocol.STATUS))
    return _read_info(session, status, status.state not in (CHECKING, BUILDING, RESTARTING, TRIAL))


class _Transfer:
    """One bounded offer, resumable transfer, activation and verified confirmation."""

    def __init__(self, session, progress, manifest, payload, reviewed_route, radio_pacing):
        """Track the manifest ID, consumed tickets and adaptive packet gap in memory."""
        self.session = session
        self.progress = progress
        self.manifest = manifest
        self.payload = payload
        self.identifier = hashlib.sha256(manifest).digest()[:4]
        self.blocks = (len(payload) + BLOCK - 1) // BLOCK
        self.route = None
        self.pacing = Pacing(session.firmware_radio(), reviewed_route, radio_pacing)
        self.spent = set()
        self.status = None
        self.activating = False
        self.confirming = False

    def _guard(self):
        """Recheck availability and update spacing when Reticulum changes routes."""
        if self.session.cancelled.is_set():
            raise InterruptedError
        route = self.session.firmware_route()
        if self.route != route:
            self.route = route
            self.progress(route=route)
            self.pacing.observe(route)
        require_route(route)

    def _fresh(self, raw):
        """Drop replies sent before a previous command consumed the node's ticket."""
        return len(raw) == 20 and raw[-4:] not in self.spent

    def _record(self, raw):
        """Retire replaced tickets, including the one in the last pre-restart status."""
        status = _Status.parse(raw)
        if self.status and self.status.ticket != status.ticket:
            self.spent.add(self.status.ticket)
        self.status = status
        return status

    def _exchange(self, command=protocol.REQUEST_STATUS, restarting=False):
        """Retry only identical commands, never reactivating on a new ticket."""
        if not restarting:
            self._guard()
        data = bytes([command])
        if command in (ACTIVATE, CONFIRM):
            data += self.identifier
            if command == ACTIVATE:
                data += struct.pack(">H", TRIAL_MINUTES)
            data += self.status.ticket
            self.spent.add(self.status.ticket)
        elif restarting:
            self.spent.add(self.status.ticket)

        def accepted(reply):
            """A settings trial can reject activation as busy without consuming its ticket."""
            return self._fresh(reply) or (
                command == ACTIVATE and len(reply) == 20 and reply[-4:] == self.status.ticket
                and reply[1] in (protocol.RESTARTING, protocol.TRIAL) and reply[2] == 15
            )

        raw = self.session.ask(data, protocol.STATUS, restarting=restarting, accepts=accepted)
        return self._record(raw)

    def _burst(self, packets, label):
        """Space each piece, including retransmissions, and allow time for radio reports."""
        start = time.monotonic()
        for index, packet in enumerate(packets, 1):
            self._guard()
            self.session.transmit(packet)
            delay = self.pacing.gap
            if self.pacing.radio_gap:
                while True:
                    seconds = f"{delay:.1f}" if delay < 1 else f"{delay:.0f}"
                    self.progress(message=f"{label} · Piece {index} · Waiting {seconds} s for radio")
                    if delay <= 5:
                        break
                    tick = 60 if delay > 120 else 5
                    _pause(self.session, tick)
                    delay -= tick
            _pause(self.session, delay)
        if self.pacing.radio_gap:
            self.progress(message="Waiting for the node to report which pieces arrived…")
        raw = self.session._receive_until(
            start, time.monotonic() + self.pacing.reply_window, protocol.STATUS,
            lambda reply: self._fresh(reply) and reply != self.status.raw, False,
        )
        if raw is None:
            self._exchange()
        else:
            self._record(raw)

    def _offer(self, offset):
        """Include a single ticket on the manifest parts, resuming at the first missing byte."""
        if not 0 <= offset < len(self.manifest):
            raise protocol.ProtocolError("The node reported an invalid firmware manifest offset.")
        self.progress(message="Sending the signed firmware manifest…", fraction=0.01)
        self._burst(
            (struct.pack(">B4sHH4s", OFFER, self.identifier, len(self.manifest), index, self.status.ticket)
             + self.manifest[index:index + PIECE] for index in range(offset, len(self.manifest), PIECE)),
            "Sending the signed manifest",
        )

    def _send_block(self, block):
        """Honor the node's bitmap, requesting a fresh report on the final missing piece."""
        if block >= self.blocks:
            raise protocol.ProtocolError("The node requested a block outside this firmware image.")
        data = self.payload[block * BLOCK:(block + 1) * BLOCK]
        count = (len(data) + PIECE - 1) // PIECE
        missing = [i for i in range(count) if not self.status.pieces & (1 << i)]
        if not missing or self.status.pieces >> count:
            raise protocol.ProtocolError("The node reported an invalid firmware block bitmap.")
        self.progress(message=f"Sending firmware block {block + 1} of {self.blocks}…",
                      fraction=0.03 + 0.80 * block / self.blocks)
        self._burst(
            (struct.pack(">B4sHB", DATA | (REPORT if i == missing[-1] else 0), self.identifier, block, i)
             + data[i * PIECE:(i + 1) * PIECE] for i in missing),
            f"Block {block + 1} of {self.blocks}",
        )

    def _stage(self, current_sequence, replace_update_id):
        """Allow one reviewed replacement, then follow only the selected manifest's signed progress."""
        # A healthy radio transfer can last hours. Bound every state by a finite
        # retry budget instead of timing out while waiting for radio airtime.
        attempts = {}
        offers = polls = 0
        if replace_update_id is not None:
            if self.status.state not in (OFFERED, RECEIVING) or self.status.change.hex() != replace_update_id:
                raise protocol.ProtocolError("The paused firmware update changed. Check for updates again.")
            if self.status.reason == 14:
                raise self.status.refusal()
            if self.status.change != self.identifier:
                # A new offer starts at zero using the current ticket. Neither a
                # cancel command nor the previous manifest's offset is valid here.
                offers = 1
                self._offer(0)
        while True:
            status = self.status
            ours = status.change == self.identifier
            if status.sequence != current_sequence or status.state in BUSY_STATES:
                raise protocol.ProtocolError(REFUSALS[15])
            if replace_update_id is not None and (not ours or status.state == IDLE):
                # If the board kept its old update or switched to another one,
                # never spend the new ticket on an unreviewed replacement.
                if status.reason:
                    raise status.refusal()
                raise protocol.ProtocolError(REFUSALS[13])
            if status.state == FAILED and (ours or offers):
                raise status.refusal()
            if status.state in (IDLE, FAILED, OFFERED):
                if status.state == OFFERED and not ours:
                    raise protocol.ProtocolError(REFUSALS[13])
                if offers and status.reason not in (0, 13, protocol.OLD_TICKET):
                    raise status.refusal()
                if offers == 5:
                    raise protocol.ProtocolError("The node did not accept the firmware manifest.")
                offers += 1
                self._offer(status.detail if status.state == OFFERED else 0)
            elif not ours:
                if status.reason:
                    raise status.refusal()
                raise protocol.ProtocolError(REFUSALS[13])
            elif status.state == READY:
                return
            elif status.state in (CHECKING, BUILDING):
                polls += 1
                if polls > 300:
                    raise protocol.ProtocolError("The node is still preparing the image. Check again later.")
                self.progress(message="Checking the firmware on the node…" if status.state == CHECKING
                              else "Building the new image on the node…")
                _pause(self.session, 2)
                self._exchange()
            elif status.state == RECEIVING:
                if status.reason == 14:
                    raise status.refusal()
                block = status.detail
                attempts[block] = attempts.get(block, 0) + 1
                if attempts[block] > 8:
                    raise protocol.ProtocolError("Transfer stalled. Check the connection and resume this update.")
                if attempts[block] > 1:
                    self.pacing.back_off()
                else:
                    self.pacing.success()
                self._send_block(block)
            else:
                raise protocol.ProtocolError("The node reported an unknown firmware state.")

    def _check_image(self, board, slot, sequence, image_hash, image_size, trial):
        """Verify the new slot and image metadata, requiring the SHA-256 prefix after trial."""
        self._guard()
        # RGNode 2.0.x checks the complete image hash before READY. Its trial
        # loop skips background hashing, so INFO may only expose a hash after CONFIRM.
        info = _read_info(self.session, self.status, require_hash=not trial)
        if (info["board"] != board or info["slot"] != slot or info["imageSize"] != image_size
                or info["sequence"] != sequence or (info["imageHash"] and info["imageHash"] != image_hash[:8].hex())):
            raise protocol.ProtocolError("The running firmware does not match the selected image.")

    def run(self, board, sequence, image_hash, image_size, replace_update_id):
        """Authorize a single trial and verify its self-test before committing the new image."""
        self.progress(message="Checking the board before transfer…", fraction=0.0)
        start = self._exchange()
        if start.state in BUSY_STATES:
            raise protocol.ProtocolError(REFUSALS[15])
        current = _read_info(self.session, start, require_hash=False)
        if current["board"] != board:
            raise protocol.ProtocolError(REFUSALS[5])
        if sequence != start.sequence + 1:
            raise protocol.ProtocolError("The firmware sequence changed. Check for updates again.")
        target_slot = 1 - current["slot"]
        self._stage(start.sequence, replace_update_id)
        self.progress(message="Starting the verified image on the node…", fraction=0.90)
        self._guard()
        self.activating = True
        status = self._exchange(ACTIVATE)
        if status.change != self.identifier or status.state not in (RESTARTING, TRIAL):
            self.activating = False
            if status.flags & FELL_BACK and status.reason == protocol.OLD_TICKET:
                raise protocol.ProtocolError("The node reports a previous rollback. Check its firmware again.")
            raise status.refusal()
        if status.state == RESTARTING:
            self.progress(message="Waiting for the node to restart…", fraction=0.92)
            _pause(self.session, 5)
            status = self._exchange(restarting=True)
        # A first status can arrive before the first loop iteration runs the self-test.
        for attempt in range(4):
            if status.state != TRIAL or status.change != self.identifier or status.sequence != sequence:
                if status.flags & FELL_BACK:
                    self.activating = False
                    raise protocol.ProtocolError("The node restored the previous firmware.")
                raise protocol.ProtocolError("The node did not report the expected firmware trial.")
            if status.flags & SELF_TEST:
                break
            if status.reason == 17 or attempt == 3:
                raise protocol.ProtocolError(REFUSALS[17])
            self.progress(message="Waiting for the firmware self-test…", fraction=0.94)
            _pause(self.session, 2)
            status = self._exchange()
        self.progress(message="Checking the trial firmware…", fraction=0.95)
        self._check_image(board, target_slot, sequence, image_hash, image_size, trial=True)
        self._guard()
        self.progress(message="Confirming the firmware…", fraction=0.97)
        self.confirming = True
        final = self._exchange(CONFIRM)
        if final.sequence != sequence or final.state in (TRIAL, RESTARTING) or final.flags & FELL_BACK:
            raise final.refusal()
        self.progress(message="Verifying the installed firmware…", fraction=0.99)
        final = self._exchange()
        # Confirmation briefly scans the former slot for an older staged manifest.
        for _ in range(5):
            if final.state != CHECKING or final.sequence != sequence:
                break
            _pause(self.session, 1)
            final = self._exchange()
        if final.state != IDLE or final.sequence != sequence or final.flags & FELL_BACK:
            raise protocol.ProtocolError("The node did not confirm the expected firmware sequence.")
        self._check_image(board, target_slot, sequence, image_hash, image_size, trial=False)
        self.progress(message="Firmware installed and verified.", fraction=1.0)


def install(session, progress, manifest: bytes, payload: bytes, board: str, sequence: int,
            image_hash: bytes, image_size: int, *, reviewed_route=None, radio_pacing=True,
            replace_update_id=None) -> None:
    """Install one verified bundle and distinguish paused transfers from uncertain trials."""
    if (not 0 < len(manifest) <= 8185 or not 0 < len(payload) <= 2 * 1024 * 1024 - 8192
            or not 0 < sequence <= 0xFFFFFFFF or len(image_hash) != 32 or image_size <= 0):
        raise protocol.ProtocolError("Invalid firmware bundle.")
    if replace_update_id is not None and (not isinstance(replace_update_id, str)
                                          or not re.fullmatch(r"[a-f0-9]{8}", replace_update_id)):
        raise protocol.ProtocolError("Invalid paused firmware update ID.")
    transfer = _Transfer(session, progress, manifest, payload, reviewed_route, radio_pacing)
    try:
        transfer.run(board, sequence, image_hash, image_size, replace_update_id)
    except (InterruptedError, TimeoutError, protocol.ProtocolError) as error:
        if isinstance(error, InterruptedError):
            reason = "Transfer stopped."
        elif isinstance(error, TimeoutError):
            reason = "The node did not reply in time."
        else:
            reason = str(error)
        if transfer.confirming:
            reason += " Confirmation may have reached the node. Check the installed firmware again."
        elif transfer.activating:
            reason += f" Any unconfirmed trial will revert after {TRIAL_MINUTES} minutes."
        elif isinstance(error, (InterruptedError, TimeoutError)):
            reason += " No activation was sent. Retry the same update to resume."
        raise protocol.ProtocolError(reason) from None
