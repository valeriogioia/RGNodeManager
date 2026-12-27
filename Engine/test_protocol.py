"""RGNode protocol vectors and simulated authenticated exchanges."""

import hashlib
import unittest
from unittest.mock import Mock, patch

if __package__:
    from . import protocol
else:
    import protocol


# Regenerate with python3 tools/gen_vectors.py.
SAMPLE = {
    "read": bytes.fromhex("0801023031385179"),
    "settings": bytes.fromhex("12010454657374020101300433be894931040001e8483801015104ff439f0079020ce4"),
    "idle": bytes.fromhex("1000000400000001000000000000000000000001"),
    "set": bytes.fromhex("090000010454657374020101300433be894931040001e8483801015104ff439f0079020ce400000001"),
    "restart": bytes.fromhex("1009000400000001dfee82110000000000000002"),
    "trial": bytes.fromhex("100a000400000001dfee8211003c000000000003"),
    "confirm": bytes.fromhex("0adfee821100000003"),
    "cancel": bytes.fromhex("0bdfee821100000003"),
    "confirmed": bytes.fromhex("1000000400000001000000000000000000000004"),
    "reverted": bytes.fromhex("1006000c00000001000000000000000000000004"),
}

VALUES = {
    "name": "Test", "wifi": "Enabled", "freq": "868.125001", "bw": "125 kHz",
    "announces": "Exclude backbones", "lat": "-12.345600", "sleep": "3.300",
}


class Radio:
    """A signed reply queue with the same filters and interrupts as the transport."""

    def __init__(self, *answers):
        """Assign ordered responses for this test only."""
        self.answers = list(answers)
        self.sent = []
        self.options = []

    def ask(self, packet, expected, *, restarting=False, allow_cancel=False, accepts=None):
        """Take only matching replies, keeping a record of what was actually sent."""
        self.sent.append(packet)
        self.options.append((restarting, allow_cancel))
        while self.answers:
            answer = self.answers.pop(0)
            if isinstance(answer, Exception):
                raise answer
            if answer[0] == expected and (accepts is None or accepts(answer)):
                return answer
        raise AssertionError("Unexpected message or no matching response.")


class SettingsTests(unittest.TestCase):
    """Cover field sizes, numeric precision and untrusted settings replies."""

    def test_wire_values(self):
        """Compare nontrivial unit conversions with the independent fixture."""
        self.assertEqual(protocol.pack(dict(reversed(VALUES.items()))), SAMPLE["settings"][1:])
        radio = Radio(SAMPLE["settings"])
        self.assertEqual(protocol.read(list(VALUES), radio.ask, Mock()), VALUES)
        self.assertEqual(radio.sent, [SAMPLE["read"]])

    def test_entire_schema(self):
        """Exercise all setting types and the minimum and maximum of every range."""
        self.assertEqual(len(protocol.FIELDS), 53)
        self.assertEqual(len(protocol.NAMES), len(protocol.FIELDS))
        for key, field in protocol.FIELDS.items():
            with self.subTest(key=key):
                if field.kind == "secret":
                    samples = ["", "set"]
                elif field.kind == "address":
                    samples = ["", "01" * 16]
                elif field.kind == "text":
                    samples = ["test", "x" * field.width]
                elif field.kind == "bandwidth":
                    samples = list(protocol.BANDWIDTHS)
                elif field.choices:
                    samples = field.choices
                else:
                    samples = [
                        protocol.decode(key, n.to_bytes(field.width, "big", signed=field.low < 0))
                        for n in (field.low, field.high)
                    ]
                for value in samples:
                    raw = protocol.encode(key, value)
                    if field.kind == "secret":
                        raw = bytes([bool(raw)])
                    self.assertEqual(protocol.decode(key, raw), value)

    def test_page_boundaries(self):
        """A missing feature consumes one ID, and delayed duplicate pages are ignored."""
        page_one = bytes.fromhex("1202010106ff")
        page_two = bytes.fromhex("120401014201006200")
        radio = Radio(page_one, page_one, page_two)
        progress = Mock()
        keys = ["wifi", "ble", "wifiPassword", "passphrase", "requester1"]
        result = protocol.read(keys, radio.ask, progress)
        self.assertEqual(radio.sent, [bytes.fromhex("080206044262"), bytes.fromhex("08044262")])
        self.assertEqual(result, {"wifi": "Enabled", "wifiPassword": "set", "passphrase": "", "requester1": ""})
        self.assertEqual(progress.call_args_list[0].kwargs, {"values": {"wifi": "Enabled"}, "unsupported": ["ble"]})
        self.assertEqual(progress.call_count, 2)

    def test_radio_neighbours_trial_and_legacy(self):
        """Read and verify just the switch on current firmware, and skip it on older boards."""
        field = "telemetry_neighbours"
        for value, enabled in (("Enabled", 1), ("Disabled", 0)):
            body = bytes([0x66, 1, enabled])
            change = hashlib.sha256(body).digest()[:4]
            trial = SAMPLE["trial"][:8] + change + SAMPLE["trial"][12:]
            radio = Radio(SAMPLE["idle"], trial, b"\x12" + body, SAMPLE["confirmed"])
            self.assertEqual(protocol.apply({field: value}, radio.ask, Mock()), {field: value})
            self.assertEqual(radio.sent, [b"\x03", b"\x09\0\0" + body + SAMPLE["idle"][-4:],
                                         b"\x08\x66", b"\x0a" + change + trial[-4:]])
        progress = Mock()
        radio = Radio(bytes.fromhex("1260010166ff70010f"))
        self.assertEqual(protocol.read(["telemetry", field, "blank"], radio.ask, progress),
                         {"telemetry": "Enabled", "blank": "15"})
        self.assertEqual(progress.call_args.kwargs["unsupported"], [field])

    def test_unset_address(self):
        """A missing requester is represented by a zero-length value on the wire."""
        self.assertEqual(protocol.pack({"requester1": "0" * 32}), b"\x62\x00")
        self.assertEqual(protocol.decode("requester1", b""), "")
        self.assertEqual(protocol.decode("requester1", bytes(16)), "")

    def test_bad_pages(self):
        """Reject truncated, repeated, misordered, oversized or noncanonical replies."""
        keys = ["wifi", "ble"]
        for page in ("", "12", "1202", "120201", "12020102", "12020100020101",
                     "1202010006010101", "1202010006", "1202010003ff", "1206ff", "10020101"):
            with self.subTest(page=page), self.assertRaises(protocol.ProtocolError):
                protocol._page(bytes.fromhex(page), keys)
        with self.assertRaises(protocol.ProtocolError):
            protocol._page(b"\x12" + bytes(275), keys)
        for key, raw in (("wifiPassword", b"x" * 5), ("passphrase", b"\x02"), ("lat", bytes(3)),
                         ("bw", bytes(4)), ("name", b"\xff"), ("requester1", bytes(17))):
            with self.subTest(key=key), self.assertRaises(protocol.ProtocolError):
                protocol.decode(key, raw)

    def test_bad_values(self):
        """Reject unsupported names, invalid UTF-8, range errors and lossy decimals locally."""
        for values in (
            {}, [], ["name"], {"updater1": ""}, {"name": None}, {"ssid": "\ud800"}, {"name": "   "},
            {"hostname": "bad-"}, {"hostname": "a.b"}, {"host0": "a" * 64}, {"wifiPassword": "é" * 17},
            {"passphrase": "\x00"}, {"port0": "0"}, {"port2": "1.0"}, {"freq": "868.0000001"},
            {"lat": "-90.001"}, {"lon": "180.001"}, {"air60": "1.01"}, {"blank": "256"},
            {"sleep": "NaN"}, {"wake": "1e3"}, {"check": "0"}, {"tx": "31"}, {"bw": "999 kHz"},
            {"requester4": "01" * 15}, {"announces": "Other"}, {"rotate": "360°"},
        ):
            with self.subTest(keys=list(values)), self.assertRaises(protocol.ProtocolError):
                protocol.apply(values, Radio().ask, Mock())
        for keys in ([], ["wifi", "wifi"], ["missing"], [None], [["ssid"]], "name"):
            with self.assertRaises(protocol.ProtocolError):
                protocol.read(keys, Radio().ask, Mock())

    def test_packet_limit(self):
        """Enforce the per-change limit without silently splitting a trial."""
        changes = {f"host{i}": "x" * 63 for i in range(4)}
        changes["name"] = "é" * 3
        self.assertEqual(len(protocol.pack(changes)), 268)
        changes["name"] += "a"
        with self.assertRaises(protocol.ProtocolError):
            protocol.apply(changes, Radio().ask, Mock())


class TrialTests(unittest.TestCase):
    """Simulate radio delays, refusals, cancellation and verification of a restart."""

    def test_accept_and_confirm(self):
        """Ignore old tickets after write, reboot and confirmation."""
        radio = Radio(
            SAMPLE["idle"], SAMPLE["idle"], SAMPLE["restart"], SAMPLE["restart"],
            SAMPLE["trial"], SAMPLE["settings"], SAMPLE["trial"], SAMPLE["confirmed"],
        )
        progress = Mock()
        with patch.object(protocol.time, "sleep") as pause:
            self.assertEqual(protocol.apply(VALUES, radio.ask, progress), VALUES)
        pause.assert_called_once_with(5)
        self.assertTrue(radio.options[2][0])
        self.assertEqual(radio.sent, [b"\x03", SAMPLE["set"], b"\x03", SAMPLE["read"], SAMPLE["confirm"]])
        self.assertEqual([call.kwargs["step"] for call in progress.call_args_list], [0, 0, 1, 2, 3])

    def test_lost_answers(self):
        """A stale ticket requires the right state and ID, then a verified result."""
        trial = SAMPLE["trial"][:2] + b"\x12" + SAMPLE["trial"][3:]
        confirmed = SAMPLE["confirmed"][:2] + b"\x12" + SAMPLE["confirmed"][3:]
        radio = Radio(SAMPLE["idle"], trial, SAMPLE["settings"], confirmed, SAMPLE["settings"])
        self.assertEqual(protocol.apply(VALUES, radio.ask, Mock()), VALUES)
        self.assertEqual(radio.sent.count(SAMPLE["set"]), 1)
        self.assertEqual(radio.sent.count(SAMPLE["read"]), 2)

    def test_settings_overlay(self):
        """A staged download or a previous firmware failure can survive a settings trial."""
        for state, reason in ((1, 0), (2, 0), (3, 0), (5, 0), (8, 10)):
            with self.subTest(state=state):
                header = bytes((16, state, reason))
                initial = header + SAMPLE["idle"][3:]
                trial = bytes((16, 10, reason)) + SAMPLE["trial"][3:]
                final = header + SAMPLE["confirmed"][3:]
                radio = Radio(initial, trial, SAMPLE["settings"], final)
                self.assertEqual(protocol.apply(VALUES, radio.ask, Mock()), VALUES)

    def test_firmware_busy(self):
        """Keep settings changes away from firmware builds, restarts and image trials."""
        for state in (4, 6, 7):
            radio = Radio(bytes((16, state)) + SAMPLE["idle"][2:])
            with self.assertRaises(protocol.ProtocolError):
                protocol.apply(VALUES, radio.ask, Mock())
            self.assertEqual(radio.sent, [b"\x03"])

    def test_wrong_change_id(self):
        """Never confirm or cancel a different updater's trial."""
        other = SAMPLE["trial"][:8] + bytes(4) + SAMPLE["trial"][12:]
        radio = Radio(SAMPLE["idle"], other)
        with self.assertRaises(protocol.ProtocolError):
            protocol.apply(VALUES, radio.ask, Mock())
        self.assertEqual(radio.sent, [b"\x03", SAMPLE["set"]])

    def test_status_errors(self):
        """Check malformed status, an existing trial and explicit rejection by the peer."""
        for raw in (b"", SAMPLE["idle"][:-1], SAMPLE["idle"] + b"\x00", b"\x11" + bytes(19),
                    b"\x10\x0b" + bytes(18)):
            with self.assertRaises(protocol.ProtocolError):
                protocol.Status.parse(raw)
        for initial in ("trial", "restart"):
            radio = Radio(SAMPLE[initial])
            with self.assertRaises(protocol.ProtocolError):
                protocol.apply(VALUES, radio.ask, Mock())
            self.assertEqual(radio.sent, [b"\x03"])
        for reason in (14, 15, 16, 18, 19):
            refused = bytearray(SAMPLE["confirmed"])
            refused[2] = reason
            refused[13] = 1
            radio = Radio(SAMPLE["idle"], bytes(refused))
            with self.assertRaises(protocol.ProtocolError):
                protocol.apply(VALUES, radio.ask, Mock())
            self.assertEqual(radio.sent, [b"\x03", SAMPLE["set"]])

    def test_mismatch_and_cancel(self):
        """Rollback on a changed value, unsupported field, malformed read or user stop."""
        for failure in (SAMPLE["settings"][:-1] + b"\x00", b"\x12\x01\xff" + SAMPLE["settings"][7:],
                        b"\x12\x01\x05", InterruptedError(), TimeoutError()):
            radio = Radio(SAMPLE["idle"], SAMPLE["trial"], failure, SAMPLE["reverted"])
            with self.assertRaisesRegex(protocol.ProtocolError, "restored"):
                protocol.apply(VALUES, radio.ask, Mock())
            self.assertEqual(radio.sent[-1], SAMPLE["cancel"])
            self.assertTrue(radio.options[-1][1])
            self.assertNotIn(SAMPLE["confirm"], radio.sent)

    def test_cancel_before_ack(self):
        """Retrieve an authoritative post-reboot ticket before cancelling an interrupted write."""
        radio = Radio(SAMPLE["idle"], InterruptedError(), SAMPLE["trial"], SAMPLE["reverted"])
        with self.assertRaisesRegex(protocol.ProtocolError, "cancelled"):
            protocol.apply(VALUES, radio.ask, Mock())
        self.assertEqual(radio.sent, [b"\x03", SAMPLE["set"], b"\x03", SAMPLE["cancel"]])
        self.assertTrue(all(option[1] for option in radio.options[-2:]))

    def test_confirmation_race(self):
        """Do not claim cancellation after an unacknowledged confirmation took effect."""
        radio = Radio(SAMPLE["idle"], SAMPLE["trial"], SAMPLE["settings"], InterruptedError(), SAMPLE["confirmed"])
        with self.assertRaisesRegex(protocol.ProtocolError, "Confirmation may have reached"):
            protocol.apply(VALUES, radio.ask, Mock())
        self.assertNotIn(SAMPLE["cancel"], radio.sent)

    def test_cancel_before_confirm_transmission(self):
        """Retrieve the still valid ticket if cancellation beat confirmation."""
        radio = Radio(SAMPLE["idle"], SAMPLE["trial"], SAMPLE["settings"], InterruptedError(),
                      SAMPLE["trial"], SAMPLE["reverted"])
        with self.assertRaisesRegex(protocol.ProtocolError, "restored"):
            protocol.apply(VALUES, radio.ask, Mock())
        self.assertEqual(radio.sent[-2:], [b"\x03", SAMPLE["cancel"]])

    def test_timeout_and_fallback(self):
        """Do not start a second trial when a reply is lost or the reboot already reverted."""
        for response in (TimeoutError(), SAMPLE["reverted"]):
            radio = Radio(SAMPLE["idle"], SAMPLE["restart"], response)
            with self.assertRaises(protocol.ProtocolError), patch.object(protocol.time, "sleep"):
                protocol.apply(VALUES, radio.ask, Mock())
            self.assertEqual(radio.sent, [b"\x03", SAMPLE["set"], b"\x03"])

    def test_protected_readback(self):
        """Confirm only presence or absence and keep plaintext out of all editor events."""
        for replacement in ("", "x" * 28):
            values = {"wifiPassword": replacement}
            change = hashlib.sha256(protocol.pack(values)).digest()[:4]
            trial = SAMPLE["trial"][:8] + change + SAMPLE["trial"][12:]
            reply = bytes((0x12, 4, 1, bool(replacement)))
            radio = Radio(SAMPLE["idle"], trial, reply, SAMPLE["confirmed"])
            progress = Mock()
            result = protocol.apply(values, radio.ask, progress)
            self.assertEqual(result, {"wifiPassword": "set" if replacement else ""})
            self.assertNotIn("x" * 28, repr(progress.call_args_list))


if __name__ == "__main__":
    unittest.main()
