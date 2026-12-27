"""Check Sideband interoperability, malformed samples and the one-shot telemetry transaction."""

from collections import deque
import threading
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch
from RNS.vendor import umsgpack
import engine
import telemetry
from test_neighbours import NEIGHBOURS

# Regenerate with python3 tools/gen_vectors.py.
TELEMETRY = {
    "request": bytes.fromhex("810991810192cb41d954fc40200000c2"),
    "reply": bytes.fromhex("8301ce6553f100049358c3c0ccff9192a672676e6f646592de000602ce0001e24003cd0fd204cd03210bef30ce0002000731ceffffffffc0"),
    "extended": bytes.fromhex(
        "8201ce6553f100ccff9192a672676e6f646592de0018320233ceabcd1234340335cdffff3603370130ce000200"
        "0a2c0338cc8239cd02003a10462847ceffffffff3bce000157c03ccd0fa03d3a3e053fcd04b040ccde41cd0352"
        "4263431444ce0001e2404521c0"
    ),
}
TIMESTAMP = 1_700_000_000.5


def sample(metrics, label="rgnode", *, battery=None):
    """Make a sparse Sideband sample with one unrelated custom sensor and an optional battery."""
    sensors = {255: [["other", [123, None]], [label, [metrics, None]]], 8: [None]}
    if battery is not None:
        sensors[4] = battery
    return umsgpack.packb(sensors)


class TelemetryTests(unittest.TestCase):
    """Check that the bridge preserves metric numbers, integer precision and optional sensors."""

    def test_wire_vectors(self):
        """Verify the command and decode RGNode's map16, signed SNR, version, flags and counter."""
        self.assertEqual(umsgpack.packb(telemetry.request_fields(TIMESTAMP)), TELEMETRY["request"])
        self.assertEqual(telemetry.decode(TELEMETRY["reply"]), {
            "telemetry": {"2": 123456, "3": 4050, "4": 0x321, "11": -17, "48": 0x020007, "49": 0xffffffff},
            "batteryPercent": 88.0,
        })

    def test_extended_wire_vector(self):
        """Decode route details, firmware progress and both counter groups in one map16."""
        self.assertEqual(telemetry.decode(TELEMETRY["extended"]), {"telemetry": {
            "50": 2, "51": 0xABCD1234, "52": 3, "53": 65535, "54": 3, "55": 1,
            "48": 0x02000A, "44": 3, "56": 130, "57": 512, "58": 16,
            "70": 40, "71": 0xFFFFFFFF,
            "59": 88000, "60": 4000, "61": 58, "62": 5, "63": 1200, "64": 222,
            "65": 850, "66": 99, "67": 20, "68": 123456, "69": 33,
        }})

    def test_extended_bounds(self):
        """Drop a bad field alone, preserving direct hops and unsigned 32-bit counters."""
        limits = {
            50: (0, 255), 52: (1, 4), 53: (0, 65535),
            56: (0, 512), 57: (1, 512), 58: (0, 16),
        }
        for number in range(50, 72):
            low, high = limits.get(number, (0, 0xFFFFFFFF))
            for value in (low, high):
                with self.subTest(number=number, value=value):
                    self.assertEqual(telemetry.decode(sample({number: value})), {"telemetry": {str(number): value}})
            for invalid in (low - 1, high + 1, True, 1.0, "1", None):
                with self.subTest(number=number, invalid=invalid):
                    result = telemetry.decode(sample({2: 90, number: invalid}))
                    self.assertEqual(result, {"telemetry": {"2": 90}})

    def test_partial_counter_groups(self):
        """A link may report only its side. A missing group must never turn into zeroes."""
        for fields in ({52: 4, 59: 1, 69: 0}, {50: 1, 51: 0, 70: 4, 71: 9}):
            result = telemetry.decode(sample(fields | {72: 1, 240: 0}))
            self.assertEqual(result, {"telemetry": {str(k): v for k, v in fields.items()}})
        self.assertIsNone(telemetry.decode(sample({72: 0, 255: 123})))

    def test_payload_limit(self):
        """Accept exactly 284 bytes and reject a well-formed sample one byte larger."""
        def padded(size):
            """Pad an unknown extension while keeping the same MessagePack bin8 header."""
            return sample({51: 0, 72: bytes(size)})

        padding = 284 - len(padded(0))
        self.assertEqual(len(padded(padding)), 284)
        self.assertEqual(telemetry.decode(padded(padding)), {"telemetry": {"51": 0}})
        self.assertIsNone(telemetry.decode(padded(padding + 1)))

    def test_optional_values(self):
        """Accept legacy firmware and skip unknown IDs, confusing key types and invalid numbers."""
        metrics = {42: 0x0102, 1: True, 2: 1.5, 3: "3300", 8: 1 << 63, 9.0: -130, 72: 100, "10": 3}
        self.assertEqual(telemetry.decode(sample(metrics, "rtnode")), {"telemetry": {"42": 258}})
        self.assertEqual(telemetry.decode(sample({2: 0}, battery=[34.5]))["batteryPercent"], 34.5)
        for battery in (42, [], [True], [-1], [101], [float("nan")], [float("inf")]):
            self.assertEqual(telemetry.decode(sample({2: 0}, battery=battery)), {"telemetry": {"2": 0}})

    def test_malformed_samples(self):
        """Ignore invalid, oversized, truncated, ambiguous and unrecognized payloads."""
        valid = TELEMETRY["reply"]
        for data in (
            None, "test", b"", b"\xc1", b"\xdf\xff\xff\xff\xff", b"\x91" * 280 + b"\x00",
            b"x" * 285, valid + b"\xc0", b"\x82\x01\x00\x01\x01", umsgpack.packb([]),
            umsgpack.packb({255: 123}), umsgpack.packb({255: [["rgnode", []]]}),
            umsgpack.packb({255: [["rgnode", [{1: 0}]], ["rtnode", [{2: 1}]]]}),
            sample({}), sample({1: None}), sample({True: 10}), sample({2: 1}, "other"), sample([0]),
            *(valid[:i] for i in range(len(valid))),
        ):
            with self.subTest(data=data):
                self.assertIsNone(telemetry.decode(data))


class TransactionTests(unittest.TestCase):
    """Drive the engine's receive callback from a simulated node, without sleeping or connecting."""

    def setUp(self):
        """Use a monotonic test clock independent of the timestamp in the signed request."""
        self.now = 0.0
        self.session = engine.Session.__new__(engine.Session)
        self.session.local = SimpleNamespace(hash=b"local")
        self.session.node = SimpleNamespace(hash=b"node")
        self.session.arrived = threading.Condition()
        self.session.cancelled = threading.Event()
        self.session.replies = deque()
        self.session.pending_telemetry = None
        self.session.last_telemetry = {}
        self.session.progress = Mock()
        self.session.select = Mock()
        self.send = Mock()
        self.session._packet = Mock(return_value=SimpleNamespace(timestamp=TIMESTAMP, send=self.send))
        clock = SimpleNamespace(monotonic=lambda: self.now, time=lambda: TIMESTAMP)
        self.enterContext(patch.object(engine, "time", clock))
        self.wait = self.enterContext(patch.object(self.session.arrived, "wait", side_effect=self.advance))

    def advance(self, seconds):
        """Advance only the monotonic timer used for response time and rate limits."""
        self.now += seconds

    def deliver(self, **overrides):
        """Inject a signed reply or a deliberately invalid variant at the current time."""
        defaults = dict(signature_validated=True, destination_hash=b"local", source_hash=self.session.node.hash,
                        timestamp=TIMESTAMP, fields={2: sample({2: 20})})
        self.session.receive(SimpleNamespace(**(defaults | overrides)))

    def request(self):
        """Exercise the same operation dispatch and public error messages as the app."""
        request = {"op": "telemetry", "node": self.session.node.hash.hex()}
        return engine.execute(self.session, request, self.session.cancelled, self.session.progress)

    def test_only_first_valid_reply(self):
        """Skip stale, unsigned, misaddressed, mixed and malformed frames, then keep the first valid answer."""
        self.deliver()

        def replies():
            """Deliver invalid packets then two valid replies, all during the same request."""
            self.advance(0.5)
            self.deliver(signature_validated=False)
            self.deliver(signature_validated=1)
            self.deliver(destination_hash=b"other")
            self.deliver(source_hash=b"other")
            self.deliver(timestamp=TIMESTAMP - 60)
            self.deliver(timestamp=TIMESTAMP + 121)
            self.deliver(timestamp=float("nan"))
            self.deliver(fields={2: b"\xc1"})
            self.deliver(fields={2.0: sample({2: 10})})
            self.deliver(fields={0xFB: b"rgfw", 0xFC: b"\x10"})
            self.deliver(fields={2: sample({2: 10}), 0xFB: b"rgfw", 0xFC: b"\x10"})
            self.advance(0.25)
            self.deliver(timestamp=TIMESTAMP + 0.1, fields={2: sample({2: 42})})
            self.deliver()

        self.send.side_effect = replies
        self.assertEqual(self.request(), {"event": "done", "telemetry": {"2": 42}, "duration": 0.75})
        self.session._packet.assert_called_once_with({9: [{1: [TIMESTAMP, False]}]})
        self.send.assert_called_once()
        self.assertEqual(self.session.progress.call_args.kwargs["step"], 1)
        self.assertIsNone(self.session.pending_telemetry)
        self.deliver()
        self.assertFalse(self.session.replies)

    def test_extended_reply(self):
        """Ignore an invalid route-only payload, then relay all valid fields in the same request."""
        def replies():
            """Deliver a bad side followed by a complete modern sample."""
            self.deliver(fields={2: sample({52: 0})})
            self.advance(0.25)
            self.deliver(fields={2: TELEMETRY["extended"]})

        self.send.side_effect = replies
        expected = telemetry.decode(TELEMETRY["extended"])
        self.assertEqual(self.request(), dict(expected, event="done", duration=0.25))
        self.send.assert_called_once()

    def test_rate_limit_per_destination(self):
        """Reject a premature repeat without sending and allow another node immediately."""
        self.send.side_effect = self.deliver
        self.assertEqual(self.request()["event"], "done")
        self.advance(59.75)
        self.assertIn("60 seconds", self.request()["message"])
        self.send.assert_called_once()
        self.session.node.hash = b"other"
        self.assertEqual(self.request()["event"], "done")
        self.session.node.hash = b"node"
        self.advance(0.25)
        self.assertEqual(self.request()["event"], "done")
        self.assertEqual(self.send.call_count, 3)

    def request_page(self, table="direct", offset=0):
        """Ask for one neighbours page through the same session and signed transport."""
        request = dict(op="neighbours", node=self.session.node.hash.hex(), table=table, offset=offset)
        return engine.execute(self.session, request, self.session.cancelled, self.session.progress)

    def test_page_authentication(self):
        """Skip unrelated, unsigned, late and replayed replies before accepting one matching page."""
        fields = {0xFB: b"rgnb", 0xFC: NEIGHBOURS["relayed"]}

        def replies():
            """Exercise the node and timestamp checks before parsing a table."""
            self.deliver(fields=fields, source_hash=b"other")
            self.deliver(fields=fields, destination_hash=b"other")
            self.deliver(fields=fields, signature_validated=False)
            self.deliver(fields=fields, timestamp=TIMESTAMP - 0.1)
            self.deliver(fields=fields, timestamp=TIMESTAMP + 60)
            self.deliver(fields={0xFB: b"rgnb", 0xFC: NEIGHBOURS["direct"]})
            self.deliver(fields={0xFB: b"rgnb", 0xFC: bytes.fromhex("12002000")})
            self.deliver()
            self.advance(1.25)
            self.deliver(fields=fields, timestamp=TIMESTAMP + 0.5)

        self.send.side_effect = replies
        result = self.request_page("relayed", 5)
        self.session._packet.assert_called_once_with({0xFB: b"rgnb", 0xFC: bytes([2, 5])})
        self.assertEqual(result["event"], "done")
        self.assertEqual(result["duration"], 1.25)
        self.assertEqual(result["neighbours"]["entries"][0]["last"], TIMESTAMP - 4.5)
        self.assertEqual(self.session.progress.call_args.kwargs["step"], 1)
        self.deliver(fields=fields)
        self.assertIsNone(self.session.pending_telemetry)
        self.assertFalse(self.session.replies)

    def test_shared_rate_limit(self):
        """Every page shares the ordinary per-node minute, including the time spent awaiting a reply."""
        self.send.side_effect = self.deliver
        self.assertEqual(self.request()["event"], "done")
        self.advance(59.75)
        self.assertIn("60 seconds", self.request_page()["message"])
        self.advance(0.25)

        def reply():
            """Wait until a slow first page arrives."""
            self.advance(15)
            self.deliver(fields={0xFB: b"rgnb", 0xFC: NEIGHBOURS["direct"]})

        self.send.side_effect = reply
        self.assertEqual(self.request_page()["event"], "done")
        self.advance(59)
        self.assertIn("60 seconds", self.request()["message"])
        self.assertIn("60 seconds", self.request_page("relayed", 5)["message"])
        self.advance(1)
        self.send.side_effect = lambda: self.deliver(fields={0xFB: b"rgnb", 0xFC: NEIGHBOURS["relayed"]})
        self.assertEqual(self.request_page("relayed", 5)["event"], "done")
        self.assertEqual(self.send.call_count, 3)

    def test_page_failures(self):
        """Distinguish an invalid signed reply, cancellation and radio silence, never inferring setup."""
        self.send.side_effect = lambda: self.deliver(fields={0xFB: b"rgnb", 0xFC: bytes.fromhex("11001000")})
        self.assertIn("Malformed", self.request_page()["message"])
        self.advance(60)
        self.send.side_effect = self.session.cancelled.set
        self.assertIn("cancelled", self.request_page()["message"])
        self.session.cancelled.clear()
        self.assertIn("60 seconds", self.request()["message"])
        self.advance(60)
        self.send.side_effect = None
        self.assertIn("Timed out", self.request_page()["message"])
        self.assertEqual(self.now, 240)
        self.assertEqual(self.send.call_count, 3)
        self.assertIsNone(self.session.pending_telemetry)

    def test_timeout_without_retry(self):
        """Start the two-minute window at transmission, independently of discovery time."""
        self.session.select.side_effect = lambda *_: self.advance(90)
        self.send.side_effect = lambda: self.deliver(fields={2: b"\xc1"})
        self.assertIn("Timed out", self.request()["message"])
        self.assertEqual(self.now, 210)
        self.send.assert_called_once()
        self.assertIsNone(self.session.pending_telemetry)

    def test_late_reply(self):
        """Ignore samples arriving after the deadline, even when the worker wakes up late."""
        def late(_):
            """Deliver the packet after a simulated sleep that exceeds the response window."""
            self.advance(121)
            self.deliver()

        self.wait.side_effect = late
        self.assertIn("Timed out", self.request()["message"])
        self.send.assert_called_once()

    def test_cancellation(self):
        """Cancel promptly before or after send and keep the cooldown only for the sent request."""
        self.session.cancelled.set()
        self.assertIn("cancelled", self.request()["message"])
        self.send.assert_not_called()
        self.session.cancelled.clear()
        self.wait.side_effect = lambda _: self.session.cancelled.set()
        self.assertIn("cancelled", self.request()["message"])
        self.wait.assert_called_once_with(0.25)
        self.assertIsNone(self.session.pending_telemetry)
        self.session.cancelled.clear()
        self.assertIn("60 seconds", self.request()["message"])
        self.send.assert_called_once()
