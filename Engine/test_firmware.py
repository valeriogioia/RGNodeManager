"""Deterministic firmware exchanges with a simulated Reticulum session."""

import hashlib
import struct
import unittest
from unittest.mock import Mock, patch

import firmware
from firmware_pacing import Pacing, Radio
import protocol


# Regenerate with python3 tools/gen_vectors.py. The transport treats the manifest
# and payload as opaque bytes that have already passed the bundle checks.
FIRMWARE = {
    "status": bytes.fromhex("03"),
    "info": bytes.fromhex("07"),
    "start": bytes.fromhex("1000000400000001000000000000000000000001"),
    "original": bytes.fromhex("11010000000fa04142434445464748000000010968656c7465635f7634"),
    "offer": bytes.fromhex("01ba7816bf0003000000000001616263"),
    "receiving": bytes.fromhex("1003000400000001ba7816bf0000000000000002"),
    "piece": bytes.fromhex("82ba7816bf00000078797a"),
    "ready": bytes.fromhex("1005000400000001ba7816bf0001000000000002"),
    "activate": bytes.fromhex("04ba7816bf000f00000002"),
    "restart": bytes.fromhex("1006000400000001ba7816bf0001000000000003"),
    "trial": bytes.fromhex("1007000600000002ba7816bf0000000000000004"),
    "unknown": bytes.fromhex("110001000010000000000000000000000000020968656c7465635f7634"),
    "confirm": bytes.fromhex("05ba7816bf00000004"),
    "confirmed": bytes.fromhex("1000000400000002000000000000000000000005"),
    "installed": bytes.fromhex("110101000010003031323334353637000000020968656c7465635f7634"),
}
FINISH = ["restart", "trial", "unknown", "confirmed", "confirmed", "installed"]
IMAGE_HASH = b"01234567" + bytes(24)


class Session:
    """Present authenticated replies in order and capture every outgoing frame."""

    def __init__(self, *answers):
        """Set up a route, reply queue and delays without any system or network I/O."""
        self.answers = [FIRMWARE[item] if isinstance(item, str) else item for item in answers]
        self.sent = []
        self.route = dict(connection="tcp", hops=1)
        self.radio = Radio()
        self.cancelled = Mock()
        self.cancelled.is_set.return_value = False
        self.cancelled.wait.return_value = False
        self.progress = Mock()
        self.reboots = 0

    def firmware_route(self):
        """Return the simulated live route."""
        return self.route

    def firmware_radio(self):
        """Return the transmitting modem profile without touching a device."""
        return self.radio

    def transmit(self, data):
        """Record a single packet."""
        self.sent.append(data)

    def _receive_until(self, started, deadline, expected, accepts, allow_cancel):
        """Respect the same signed reply and late-ticket filters as the session."""
        while self.answers:
            packet = self.answers.pop(0)
            if packet is None:
                return None
            if isinstance(packet, Exception):
                raise packet
            if packet[0] == expected and (accepts is None or accepts(packet)):
                return packet
        raise AssertionError("Unexpected request or no matching reply.")

    def ask(self, data, expected, *, restarting=False, accepts=None):
        """Record a request and supply the next matching answer."""
        self.transmit(data)
        if restarting:
            self.reboots += 1
        return self._receive_until(0, 0, expected, accepts, False)

    def install(self, manifest=b"abc", payload=b"xyz", **options):
        """Attempt one transfer with synthetic manifest and image metadata."""
        firmware.install(self, self.progress, manifest, payload, "heltec_v4", 2, IMAGE_HASH, 4096, **options)


class FirmwareTests(unittest.TestCase):
    """Cover happy path, resumed uploads, interruption and unsafe confirmations."""

    def test_complete_wire_exchange(self):
        """Compare every frame and discard duplicates from before each command or reboot."""
        session = Session("start", "original", "start", "receiving", "receiving", "ready",
                          "ready", "restart", "restart", "trial", "unknown", "trial",
                          "confirmed", "confirmed", "unknown", "installed")
        session.install()
        self.assertEqual(session.reboots, 1)
        self.assertEqual(session.sent, [FIRMWARE[key] for key in (
            "status", "info", "offer", "piece", "activate", "status", "info",
            "confirm", "status", "info", "info",
        )])
        self.assertEqual(session.progress.call_args.kwargs["fraction"], 1)
        self.assertFalse(session.answers)

    def test_inspect(self):
        """Wait for the running image hash except during a trial that cannot compute it."""
        session = Session("trial", "unknown")
        info = firmware.inspect_node(session, session.progress)
        self.assertEqual(info, dict(board="heltec_v4", sequence=2, slot=1, imageSize=4096,
                                    state=7, imageHash="", route=session.route, radioInterval=session.radio.gap(),
                                    updateID="ba7816bf"))
        session = Session("confirmed", "unknown", "installed")
        session.route = dict(connection="unknown", hops=0)
        info = firmware.inspect_node(session, session.progress)
        self.assertEqual(info["route"]["connection"], "unknown")
        self.assertEqual(info["imageHash"], IMAGE_HASH[:8].hex())
        self.assertEqual(session.sent, [b"\x03", b"\x07", b"\x07"])

    def test_usable_routes(self):
        """The radio choice affects pacing only. All paths require a matching trial."""
        for connection, hops, radio, expected in (
                ("tcp", 1, True, 0.05), ("tcp", 2, False, 0.05), ("tcp", 3, True, 14.08),
                ("local", 0, False, 0.05), ("local", 1, True, 14.08), ("lora", 1, False, 14.08),
                ("lora", 2, True, 14.08), ("reticulum", 3, True, 14.08)):
            with self.subTest(connection=connection, hops=hops, radio=radio):
                session = Session("start", "original", "receiving", "ready", *FINISH)
                session.radio = Radio(sf=8, bandwidth=250000)
                session.route = dict(connection=connection, hops=hops)
                session.install(reviewed_route=session.route, radio_pacing=radio)
                waits = [call.args[0] for call in session.cancelled.wait.call_args_list]
                self.assertAlmostEqual(sum(waits[:-1]), 2 * expected)
                self.assertIn(FIRMWARE["confirm"], session.sent)
                session.progress.assert_any_call(route=session.route)

    def test_changed_route_restores_radio_spacing(self):
        """An IP-only choice cannot follow a later reroute or a different hop count."""
        session = Session("receiving", "original", "ready", *FINISH)
        session.route = dict(connection="tcp", hops=2)
        original = session.route
        new = dict(connection="tcp", hops=3)
        session.radio = Radio(sf=8, bandwidth=250000)
        session.cancelled.wait.side_effect = lambda _: setattr(session, "route", new)
        session.install(payload=bytes(512), reviewed_route=original, radio_pacing=False)
        waits = session.cancelled.wait.call_args_list
        self.assertEqual(waits[0].args[0], 0.05)
        self.assertAlmostEqual(sum(call.args[0] for call in waits[1:-1]), 14.08)
        session.progress.assert_any_call(route=new)

    def test_airtime_and_loss(self):
        """Match the RGNode 483-byte reference calculation, including both radio headers."""
        route = dict(connection="tcp", hops=2)
        radio = Radio.from_settings({"sf": "SF8", "bw": "250 kHz", "cr": "4/5",
                                     "air15": "0", "air60": "2.5", "airTransit": "10"})
        self.assertAlmostEqual(Radio().gap(), 27.66848)
        self.assertAlmostEqual(radio.gap(), 28.16)
        self.assertGreater(Radio(sf=9).gap(), Radio().gap())
        self.assertGreater(Radio(cr=8).gap(), Radio().gap())
        pacing = Pacing(radio, None, False)
        pacing.observe(route)
        self.assertAlmostEqual(pacing.reply_window, 84.48)
        for _ in range(8):
            pacing.back_off()
        self.assertAlmostEqual(pacing.gap, 28.16)
        pacing.observe(dict(connection="tcp", hops=1))
        self.assertEqual(pacing.gap, 1)
        self.assertEqual(pacing.reply_window, 15)

    def test_long_radio_transfer(self):
        """A progressing radio transfer can exceed an hour without bypassing the trial checks."""
        session = Session("receiving", "original", "ready", *FINISH)
        session.route = dict(connection="lora", hops=1)
        session.radio = Radio(sf=12)
        elapsed = 0

        def advance(delay):
            """Charge each interruptible delay to a virtual clock."""
            nonlocal elapsed
            elapsed += delay
            return False

        session.cancelled.wait.side_effect = advance
        with patch.object(firmware.time, "monotonic", side_effect=lambda: elapsed):
            session.install(payload=bytes(4096))
        self.assertGreater(elapsed, 3600)
        self.assertIn(FIRMWARE["confirm"], session.sent)
        self.assertEqual(session.progress.call_args.kwargs["fraction"], 1)

    def test_radio_cancellation(self):
        """Long radio waits remain interruptible before any activation."""
        session = Session("receiving", "original")
        session.radio = Radio(sf=12)
        session.route = dict(connection="lora", hops=1)
        session.cancelled.wait.return_value = True
        with self.assertRaisesRegex(protocol.ProtocolError, "resume"):
            session.install(payload=bytes(512))
        session.cancelled.wait.assert_called_once_with(60)
        self.assertEqual(len(session.sent), 3)

    def test_bad_information(self):
        """Reject truncated, ambiguous and mismatched INFO frames before sending a manifest."""
        raw = FIRMWARE["original"]
        for packet in (raw[:19], raw[:-1], raw + b"!", raw[:1] + b"\x02" + raw[2:],
                       raw[:2] + b"\xff" + raw[3:], raw[:-1] + b"\x00", FIRMWARE["installed"],
                       raw[:-9] + b"wrongtype", raw[:3] + bytes(4) + raw[7:]):
            session = Session("start", packet)
            with self.subTest(packet=packet), self.assertRaises(protocol.ProtocolError):
                session.install()
            self.assertEqual(session.sent, [b"\x03", b"\x07"])

    def test_resume_and_retransmit(self):
        """Skip stored blocks and pieces, adapt the pacing and request a report on the tail."""
        partial = FIRMWARE["receiving"][:12] + struct.pack(">HHI", 1, 2, 2)
        retry = partial[:14] + struct.pack(">HI", 3, 2)
        payload = bytes(4096) + b"x" * 256 + b"y" * 256 + b"z"
        session = Session(partial, "original", retry, "ready", *FINISH)
        session.install(payload=payload)
        self.assertEqual(session.sent[2], b"\x02" + bytes.fromhex("ba7816bf000100") + b"x" * 256)
        self.assertEqual(session.sent[3:5], [bytes.fromhex("82ba7816bf0001027a")] * 2)
        self.assertEqual([x.args[0] for x in session.cancelled.wait.call_args_list[:3]], [0.05, 0.05, 0.10])

    def test_transfer_speed_recovers_after_a_retry(self):
        """One repeated block must not leave the rest of a TCP transfer at reduced speed."""
        def partial(block):
            """Leave only the final piece of each full block outstanding."""
            return FIRMWARE["receiving"][:12] + struct.pack(">HHI", block, 0x7fff, 2)

        session = Session(partial(0), "original", None, partial(0), partial(1), partial(2), "ready", *FINISH)
        session.install(payload=bytes(3 * firmware.BLOCK))
        packets = [packet for packet in session.sent if packet[0] == firmware.DATA | firmware.REPORT]
        self.assertEqual([int.from_bytes(packet[5:7], "big") for packet in packets], [0, 0, 1, 2])
        self.assertEqual([call.args[0] for call in session.cancelled.wait.call_args_list[:4]],
                         [0.05, 0.1, 0.05, 0.05])

    def test_explicit_replacement(self):
        """A reviewed old ID allows one fresh offer, never a cancel or an unverified activation."""
        for state in (firmware.OFFERED, firmware.RECEIVING):
            paused = struct.pack(">BBBBI4sHHI", 16, state, 0, 4, 1, b"prev", 256, 1, 1)
            session = Session(paused, "original")
            with self.subTest(state=state), self.assertRaisesRegex(protocol.ProtocolError, "different update"):
                session.install()
            self.assertEqual(session.sent, [FIRMWARE["status"], FIRMWARE["info"]])
            session = Session(paused, "original", "receiving", "ready", *FINISH)
            session.install(replace_update_id=b"prev".hex())
            self.assertEqual(session.sent, [FIRMWARE[key] for key in (
                "status", "info", "offer", "piece", "activate", "status", "info", "confirm", "status", "info",
            )])

    def test_replacement_manifest_can_span_packets(self):
        """Resume at a partial offset only after the new manifest ID has been acknowledged."""
        paused = struct.pack(">BBBBI4sHHI", 16, 1, 0, 4, 1, b"prev", 256, 0, 1)
        manifest = b"m" * 520
        update = hashlib.sha256(manifest).digest()[:4]
        partial = struct.pack(">BBBBI4sHHI", 16, 1, 0, 4, 1, update, 256, 0, 2)
        session = Session(paused, "original", partial, InterruptedError())
        with self.assertRaisesRegex(protocol.ProtocolError, "No activation"):
            session.install(manifest=manifest, replace_update_id=b"prev".hex())
        for packet, offset, ticket in zip(session.sent[2:], (0, 256, 512, 256, 512), (1, 1, 1, 2, 2), strict=True):
            self.assertEqual(packet, struct.pack(">B4sHHI", 1, update, 520, offset, ticket)
                             + manifest[offset:offset + 256])

    def test_replacement_requires_exact_paused_id(self):
        """A malformed confirmation, different update, active build or changed image blocks the offer."""
        for invalid in ("", "123", "AABBCCDD", "1234567z", "abcd12345", 12345678, True, []):
            session = Session()
            with self.subTest(invalid=invalid), self.assertRaises(protocol.ProtocolError):
                session.install(replace_update_id=invalid)
            self.assertFalse(session.sent)
        for state in (0, 2, 4, 5, 6, 7, 8, 9, 10):
            changed = struct.pack(">BBBBI4sHHI", 16, state, 0, 4, 1, b"prev", 0, 0, 1)
            session = Session(changed, "original")
            with self.subTest(state=state), self.assertRaises(protocol.ProtocolError):
                session.install(replace_update_id=b"prev".hex())
            self.assertTrue(all(packet[0] in (3, 7) for packet in session.sent))
        for identifier, reason, sequence in ((b"else", 0, 1), (b"prev", 14, 1), (b"prev", 0, 2)):
            changed = struct.pack(">BBBBI4sHHI", 16, 3, reason, 4, sequence, identifier, 0, 0, 1)
            session = Session(changed, "original" if sequence == 1 else "installed")
            with self.subTest(identifier=identifier, reason=reason), self.assertRaises(protocol.ProtocolError):
                session.install(replace_update_id=b"prev".hex())
            self.assertEqual(session.sent, [FIRMWARE["status"], FIRMWARE["info"]])

    def test_no_second_replacement(self):
        """Require the new ID through activation even after an apparent successful replacement."""
        paused = struct.pack(">BBBBI4sHHI", 16, 3, 0, 4, 1, b"prev", 0, 0, 1)
        for state, reason, identifier in ((3, 2, b"prev"), (1, 13, b"else"), (5, 0, b"else"),
                                          (0, 0, bytes(4)), (8, 1, bytes(4))):
            changed = struct.pack(">BBBBI4sHHI", 16, state, reason, 4, 1, identifier, 0, 0, 2)
            for received in ([], ["receiving"]):
                session = Session(paused, "original", *received, changed)
                with self.subTest(state=state, received=received), self.assertRaises(protocol.ProtocolError):
                    session.install(replace_update_id=b"prev".hex())
                expected = ["status", "info", "offer"] + (["piece"] if received else [])
                self.assertEqual(session.sent, [FIRMWARE[key] for key in expected])

    def test_manifest_resume_and_missing_report(self):
        """Recover from a lost report and honor an authenticated partial manifest."""
        manifest = b"m" * 520
        update = hashlib.sha256(manifest).digest()[:4]
        partial = struct.pack(">BBBBI4sHHI", 16, 1, 0, 4, 1, update, 256, 0, 2)
        rejection = struct.pack(">BBBBIIII", 16, 8, 2, 4, 1, 0, 0, 2)
        session = Session("start", "original", None, partial, rejection)
        with self.assertRaisesRegex(protocol.ProtocolError, "release key"):
            session.install(manifest=manifest)
        self.assertEqual(session.sent[5], b"\x03")
        for index, offset in enumerate((0, 256, 512), 2):
            self.assertEqual(session.sent[index], struct.pack(">B4sHHI", 1, update, 520, offset, 1)
                             + manifest[offset:offset + 256])
        self.assertEqual(session.sent[6], struct.pack(">B4sHHI", 1, update, 520, 256, 2) + b"m" * 256)

    def test_checking_and_building(self):
        """Allow the board to prepare and verify its image without sending extra data."""
        checking = b"\x10\x02" + FIRMWARE["receiving"][2:]
        building = b"\x10\x04" + FIRMWARE["receiving"][2:]
        session = Session("start", "original", checking, "receiving", building, "ready", *FINISH)
        session.install()
        self.assertEqual(session.sent[2:6], [FIRMWARE["offer"], b"\x03", FIRMWARE["piece"], b"\x03"])

    def test_busy_or_wrong_update(self):
        """Never overwrite a different staged update, a settings trial or a newer sequence."""
        foreign = FIRMWARE["ready"][:8] + bytes(4) + FIRMWARE["ready"][12:]
        for status, info in (("confirmed", "installed"), ("trial", "unknown"),
                             (foreign, "original"), (b"\x10\x0a" + FIRMWARE["start"][2:], "original")):
            session = Session(status, info)
            with self.subTest(status=status), self.assertRaises(protocol.ProtocolError):
                session.install()
            self.assertTrue(all(packet[0] in (3, 7) for packet in session.sent))

    def test_bounded_retries(self):
        """A stalled peer, bad block or impossible bitmap must never reach activation."""
        for answers in (["receiving", "original", *([None, "receiving"] * 8)],
                        ["start", "original", *([None, "start"] * 5)],
                        [FIRMWARE["receiving"][:12] + struct.pack(">HHI", 1, 0, 2), "original"],
                        [FIRMWARE["receiving"][:12] + struct.pack(">HHI", 0, 2, 2), "original"]):
            session = Session(*answers)
            with self.assertRaises(protocol.ProtocolError):
                session.install()
            self.assertNotIn(FIRMWARE["activate"], session.sent)

    def test_unavailable_route_and_cancellation(self):
        """An off-route session stops immediately, even in the middle of a block."""
        session = Session()
        session.route = dict(connection="unknown", hops=0)
        with self.assertRaisesRegex(protocol.ProtocolError, "Reticulum route"):
            session.install()
        self.assertFalse(session.sent)
        session = Session("receiving", "original")
        session.cancelled.wait.side_effect = lambda _: setattr(session, "route", dict(connection="unknown", hops=0))
        with self.assertRaisesRegex(protocol.ProtocolError, "Reticulum route"):
            session.install(payload=bytes(512))
        self.assertEqual(len(session.sent), 3)
        session = Session("receiving", "original")
        session.cancelled.wait.return_value = True
        with self.assertRaisesRegex(protocol.ProtocolError, "resume"):
            session.install(payload=bytes(512))
        self.assertEqual(len(session.sent), 3)

    def test_unverified_trial(self):
        """Never confirm a failed self-test, wrong image, slot, sequence or trial ID."""
        trial, info = FIRMWARE["trial"], FIRMWARE["installed"]
        for responses in ((trial[:3] + b"\x04" + trial[4:],) * 4, (trial[:8] + bytes(4) + trial[12:],),
                          (trial[:4] + bytes(4) + trial[8:],), ("trial", info[:-9] + b"wrongtype"),
                          ("trial", info[:2] + b"\x00" + info[3:]), ("trial", info[:7] + bytes(8) + info[15:]),
                          ("trial", info[:3] + struct.pack(">I", 2048) + info[7:]), (TimeoutError(),),
                          (InterruptedError(),)):
            session = Session("ready", "original", "restart", *responses)
            with self.subTest(responses=responses), self.assertRaisesRegex(protocol.ProtocolError, "revert"):
                session.install()
            self.assertNotIn(FIRMWARE["confirm"], session.sent)

    def test_self_test_can_finish_after_first_reply(self):
        """Only confirm once a fresh matching trial reports a passed self-test."""
        trial = FIRMWARE["trial"]
        pending = trial[:3] + b"\x04" + trial[4:]
        session = Session("ready", "original", "restart", pending, *FINISH[1:])
        session.install()
        self.assertEqual(session.sent[3:7], [b"\x03", b"\x03", b"\x07", FIRMWARE["confirm"]])

    def test_no_second_activation_after_rollback(self):
        """A lost activation answer followed by a rollback flag must end the attempt."""
        lost = FIRMWARE["ready"][:2] + b"\x12\x05" + FIRMWARE["ready"][4:16] + struct.pack(">I", 3)
        session = Session("ready", "original", lost)
        with self.assertRaises(protocol.ProtocolError):
            session.install()
        self.assertEqual(session.sent.count(FIRMWARE["activate"]), 1)

    def test_explicit_refusals(self):
        """Stop on flash failure, low power or a competing settings trial with the same ticket."""
        for state, reason, ticket, message in ((3, 14, 2, "flash"), (5, 11, 3, "battery"), (10, 15, 2, "busy")):
            answer = struct.pack(">BBBBI4sHHI", 16, state, reason, 0, 1, bytes.fromhex("ba7816bf"), 0, 0, ticket)
            session = Session("start" if state == 3 else "ready", "original", answer)
            with self.subTest(state=state), self.assertRaisesRegex(protocol.ProtocolError, message):
                session.install()
            self.assertNotIn(FIRMWARE["confirm"], session.sent)

    def test_post_confirmation_scan(self):
        """A previous manifest in the former app slot may cause a brief checking state."""
        checking = b"\x10\x02" + FIRMWARE["confirmed"][2:]
        session = Session("ready", "original", "restart", "trial", "unknown", checking, checking,
                          "confirmed", "installed")
        session.install()
        self.assertEqual(session.sent[-3:], [b"\x03", b"\x03", b"\x07"])

    def test_confirmation_must_be_verified(self):
        """Check status and the running hash again even after the node takes confirmation."""
        installed = FIRMWARE["installed"]
        for responses in ((TimeoutError(),), (InterruptedError(),), ("confirmed", "confirmed", "original"),
                          ("confirmed", "confirmed", installed[:7] + bytes(8) + installed[15:]),
                          ("confirmed", "confirmed", *(["unknown"] * 21))):
            session = Session("ready", "original", "restart", "trial", "unknown", *responses)
            with self.assertRaisesRegex(protocol.ProtocolError, "Check the installed firmware"):
                session.install()
            self.assertEqual(session.sent.count(FIRMWARE["confirm"]), 1)
            self.assertLess(session.progress.call_args.kwargs["fraction"], 1)
