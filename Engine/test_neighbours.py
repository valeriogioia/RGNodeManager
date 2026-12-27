"""RadioNeighbours.h page fixtures, pagination boundaries and wire checks."""

from struct import pack
import unittest
from RNS.vendor import umsgpack
import neighbours
import protocol

# Regenerate with python3 tools/gen_vectors.py.
NEIGHBOURS = {
    "setting": bytes.fromhex("12660101"),
    "direct_request": bytes.fromhex("82ccfbc40472676e62ccfcc4020100"),
    "relayed_request": bytes.fromhex("82ccfbc40472676e62ccfcc4020205"),
    "direct": bytes.fromhex(
        "1102100000000000015180"
        "01010101010101010101010101010101 81 61636e5eeff2e60004d2000005011170 02020202020202020202020202020202"
        "01010101010101010101010101010101 02 ffffffff80808080000100000a00000a"
    ),
    "relayed": bytes.fromhex(
        "1206200500000000015180 01 03030303030303030303030303030303"
        "04040404040404040404040404040404 03 10 61636e5eeff2e60004d2000005011170"
    ),
}
TIME = 1_700_000_000.5


class NeighbourTests(unittest.TestCase):
    """Check all valid representations against synthetic, independent firmware fixtures."""

    def test_request(self):
        """Keep zero offsets, use the public LXMF custom fields and bound each request."""
        for table, offset in (("direct", 0), ("relayed", 5)):
            self.assertEqual(umsgpack.packb(neighbours.request_fields(table, offset)), NEIGHBOURS[table + "_request"])
        for table, offset in (("unknown", 0), ([], 0), ("direct", 16), ("relayed", 32), ("relayed", -1),
                              ("direct", 1.0), ("direct", True), ("direct", None)):
            with self.subTest(table=table, offset=offset), self.assertRaises(protocol.ProtocolError):
                neighbours.request_fields(table, offset)

    def test_direct_and_device(self):
        """One identity can be on two media. Bluetooth has no SNR and may have no RSSI."""
        page = neighbours.decode(NEIGHBOURS["direct"], TIME)
        lora, ble = page.pop("entries")
        self.assertEqual(page, dict(table="direct", total=2, capacity=16, offset=0, evicted=0, time=TIME,
                                    since=TIME - 86400))
        self.assertEqual(lora, dict(identity="01" * 16, medium="LoRa", hops=1, device="02" * 16, relay=None,
                                    rssi=[-97, -99, -110, -94], snr=[-4.25, -3.5, -6.5, 0],
                                    samples=1234, first=TIME - 70000, last=TIME - 5))
        self.assertEqual(ble, dict(identity="01" * 16, medium="Bluetooth", hops=1, device=None, relay=None,
                                   rssi=[None] * 4, snr=[None] * 4, samples=1, first=TIME - 10, last=TIME - 10))

    def test_relays(self):
        """Keep two observations of the same identity through different relays distinct."""
        body = NEIGHBOURS["relayed"]
        page = neighbours.decode(body, TIME)
        self.assertEqual((page["table"], page["offset"], page["total"], page["capacity"]), ("relayed", 5, 6, 32))
        entry, = page["entries"]
        self.assertEqual(entry, dict(identity="04" * 16, medium="LoRa", relay="03" * 16, hops=3, device=None,
                                     rssi=[-97, -99, -110, -94], snr=[-4.25, -3.5, -6.5, 0],
                                     samples=1234, first=TIME - 70000, last=TIME - 5))
        two = bytes.fromhex("120220000000000001518002") + body[12:28] + b"\x05" * 16 + body[28:]
        two += body[28:44] + bytes([2, 0x11]) + body[46:]
        entries = neighbours.decode(two, TIME)["entries"]
        self.assertEqual([item["relay"] for item in entries], ["03" * 16, "05" * 16])

    def test_empty_and_full_tables(self):
        """Check exact empty representations and all 16 direct and 32 relayed entries across pages."""
        for direct, capacity, size in ((True, 16, 8), (False, 32, 7)):
            def header(total, offset):
                """Build a bounded table header with a 24-bit eviction counter."""
                return pack(">BBBB3sI", 0x11 if direct else 0x12, total, capacity, offset, b"\x01\x02\x03", 3600)

            self.assertEqual(neighbours.decode(header(0, 0) + (b"" if direct else b"\0"), TIME)["entries"], [])
            received = []
            for offset in range(0, capacity, size):
                data = header(capacity, offset) + (b"" if direct else b"\x01" + b"\x42" * 16)
                for index in range(offset, min(offset + size, capacity)):
                    data += bytes([index + 1]) * 16 + (b"\x01" if direct else b"\x02\x10")
                    data += bytes.fromhex("61636e5eeff2e600ffff000000000001")
                page = neighbours.decode(data, TIME)
                self.assertEqual((page["offset"], page["evicted"]), (len(received), 66051))
                self.assertEqual(page["entries"][0]["samples"], 65535)
                received.extend(page["entries"])
            self.assertEqual(len(received), capacity)

    def test_malformed(self):
        """Reject cut entries, extra bytes, invalid media, identities, relay indices and counts."""
        direct, relayed = NEIGHBOURS["direct"], NEIGHBOURS["relayed"]
        broken = [None, "text", direct + b"\x01", relayed + bytes(276), direct[:11] + direct[60:] * 2,
                  direct[:11] + bytes(16) + direct[27:], direct[:44] + bytes(16) + direct[60:],
                  relayed[:12] + bytes(16) + relayed[28:], direct[:36] + bytes(2) + direct[38:]]
        for body in direct, relayed:
            broken.extend(body[:i] for i in range(len(body)))
        for body, positions in ((direct, [(0, 0x13), (1, 1), (2, 0), (3, 5), (27, 0xC1), (27, 0x83),
                                          (38, 2), (81, 0)]),
                                (relayed, [(1, 33), (11, 0), (11, 2), (44, 1), (45, 0x11), (45, 0x90)])):
            for position, value in positions:
                broken.append(body[:position] + bytes([value]) + body[position + 1:])
        for index, body in enumerate(broken):
            with self.subTest(index=index), self.assertRaises(ValueError):
                neighbours.decode(body, TIME)
        for timestamp in (True, None, float("inf"), float("nan"), -1):
            with self.assertRaises(ValueError):
                neighbours.decode(direct, timestamp)
