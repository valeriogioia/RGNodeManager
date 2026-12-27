"""Resolve synthetic Reticulum identities without connecting to any interface."""

from types import SimpleNamespace
import unittest
from unittest.mock import patch
import LXMF
import RNS
from RNS.vendor import umsgpack
import neighbour_names


class NameTests(unittest.TestCase):
    """Cover both LXMF announce formats, exact matches and bounded requests."""

    def setUp(self):
        """Use unique identities and a private in-memory announce cache."""
        self.one = "11" * 16
        self.two = "22" * 16
        self.cache = {}
        self.resolver = neighbour_names.Resolver()
        self.start = 100
        self.enterContext(patch.object(RNS.Identity, "recall", side_effect=self.recall))
        self.send = self.enterContext(patch.object(RNS.Transport, "request_path"))
        self.clock = self.enterContext(patch.object(neighbour_names.time, "monotonic", return_value=self.start))

    def recall(self, destination, _no_use=False):
        """Cache reads should not artificially prolong a destination's lifetime."""
        self.assertTrue(_no_use)
        return self.cache.get(destination)

    def put(self, key, data, aspect="delivery", actual=None):
        """Keep identities distinct even if a cached entry is corrupt."""
        destination = RNS.Destination.hash_from_name_and_identity("lxmf." + aspect, bytes.fromhex(key))
        self.cache[destination] = SimpleNamespace(hash=bytes.fromhex(actual or key), app_data=data)

    def test_delivery_and_propagation(self):
        """Prefer the delivery name and fall back only to a valid propagation name."""
        metadata = {LXMF.PN_META_NAME: b"Summit", LXMF.PN_META_IMPL_NAME: b"LXMF", LXMF.PN_META_VERSION: b"1"}
        data = umsgpack.packb([None, 42, True, 128, 128, [1, 2, 3], metadata])
        for key in (self.one, self.two):
            self.put(key, data, "propagation")
        self.put(self.one, umsgpack.packb(["  Café  ".encode(), None]))
        self.assertEqual(self.resolver.lookup([self.one, self.two]), {self.one: "Café", self.two: "Summit"})
        self.send.assert_not_called()

    def test_throttle_and_late_announce(self):
        """Do not generate network requests for resolved hashes or repeat a recent request."""
        self.assertEqual(self.resolver.lookup([self.one, self.one, self.two]), {})
        self.send.assert_called_once_with(RNS.Destination.hash(bytes.fromhex(self.one), "lxmf", "delivery"))
        self.clock.return_value += 14
        self.assertEqual(self.resolver.lookup([self.two]), {})
        self.assertEqual(self.send.call_count, 1)
        self.clock.return_value += 1
        self.resolver.lookup([self.one, self.two])
        self.assertEqual(self.send.call_count, 2)
        self.send.assert_called_with(RNS.Destination.hash(bytes.fromhex(self.two), "lxmf", "delivery"))
        self.put(self.two, b"North")
        self.clock.return_value += 20
        self.assertEqual(self.resolver.lookup([self.one, self.two]), {self.two: "North"})
        self.assertEqual(self.send.call_count, 2)

    def test_untrusted_or_mismatched_names(self):
        """Drop oversized, ambiguous or malformed labels while keeping other names."""
        for data in (b"", b" ", b"ABC\nDEF", b"\xff", b"\x92", b"a" * 97, b"b" * 513, "East\u202e".encode()):
            self.put(self.one, data)
            self.assertIsNone(neighbour_names.display_name(self.one))
        self.put(self.one, b"Wrong name", actual=self.two)
        self.put(self.two, b"Relay")
        self.send.side_effect = RuntimeError()
        self.assertEqual(self.resolver.lookup([self.one, self.two]), {self.two: "Relay"})

    def test_invalid_queries(self):
        """Reject unrelated IPC data before requesting a path."""
        for keys in (None, [], self.one, [self.one] * 97, ["0" * 32], ["a"*31], [None], [self.one, "bad"]):
            with self.assertRaises(ValueError):
                self.resolver.lookup(keys)
        self.send.assert_not_called()
