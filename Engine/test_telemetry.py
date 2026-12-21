"""Check Sideband interoperability, malformed samples and the one-shot telemetry transaction."""

from collections import deque
import threading
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch
from RNS.vendor import umsgpack
import engine
import telemetry

# Regenerate with python3 tools/gen_vectors.py.
TELEMETRY = {
    "request": bytes.fromhex("810991810192cb41d954fc40200000c2"),
    "reply": bytes.fromhex("8301ce6553f100049358c3c0ccff9192a672676e6f646592de000602ce0001e24003cd0fd204cd03210bef30ce0002000731ceffffffffc0"),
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

    def test_optional_values(self):
        """Accept legacy firmware and skip unknown IDs, confusing key types and invalid numbers."""
        metrics = {42: 0x0102, 1: True, 2: 1.5, 3: "3300", 8: 1 << 63, 9.0: -130, 50: 100, "10": 3}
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
