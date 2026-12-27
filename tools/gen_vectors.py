"""Generate deterministic RGNode frames for the settings, firmware, telemetry and radio observations.

The examples use the public RGNode wire layouts with synthetic counters.
No identity, network access or application imports are required.
"""

from hashlib import sha256
from struct import pack


def vectors() -> dict[str, bytes]:
    """Encode an independent fixture of a settings trial using explicit byte layouts."""
    fields = (
        pack(">BB4s", 1, 4, b"Test"),
        pack(">BBB", 2, 1, 1),
        pack(">BBI", 48, 4, 868_125_001),
        pack(">BBI", 49, 4, 125_000),
        pack(">BBB", 56, 1, 1),
        pack(">BBi", 81, 4, -12_345_600),
        pack(">BBH", 121, 2, 3300),
    )
    values = b"".join(fields)
    change = sha256(values).digest()[:4]
    return {
        "read": b"\x08" + bytes(field[0] for field in fields),
        "settings": b"\x12" + values,
        "idle": pack(">BBBBIIII", 16, 0, 0, 4, 1, 0, 0, 1),
        "set": pack(">BH", 9, 0) + values + pack(">I", 1),
        "restart": pack(">BBBBI4sHHI", 16, 9, 0, 4, 1, change, 0, 0, 2),
        "trial": pack(">BBBBI4sHHI", 16, 10, 0, 4, 1, change, 60, 0, 3),
        "confirm": pack(">B4sI", 10, change, 3),
        "cancel": pack(">B4sI", 11, change, 3),
        "confirmed": pack(">BBBBIIII", 16, 0, 0, 4, 1, 0, 0, 4),
        "reverted": pack(">BBBBIIII", 16, 6, 0, 12, 1, 0, 0, 4),
    }


def firmware_vectors() -> dict[str, bytes]:
    """Encode an independent synthetic transfer with a short manifest and one partial block."""
    manifest = b"abc"
    update = sha256(manifest).digest()[:4]
    board = b"heltec_v4"
    return {
        "status": bytes([3]),
        "info": bytes([7]),
        "start": pack(">BBBBIIII", 16, 0, 0, 4, 1, 0, 0, 1),
        "original": pack(">BBBI8sIB", 17, 1, 0, 4000, b"ABCDEFGH", 1, len(board)) + board,
        "offer": pack(">B4sHHI", 1, update, len(manifest), 0, 1) + manifest,
        "receiving": pack(">BBBBI4sHHI", 16, 3, 0, 4, 1, update, 0, 0, 2),
        "piece": pack(">B4sHB", 130, update, 0, 0) + b"xyz",
        "ready": pack(">BBBBI4sHHI", 16, 5, 0, 4, 1, update, 1, 0, 2),
        "activate": pack(">B4sHI", 4, update, 15, 2),
        "restart": pack(">BBBBI4sHHI", 16, 6, 0, 4, 1, update, 1, 0, 3),
        "trial": pack(">BBBBI4sHHI", 16, 7, 0, 6, 2, update, 0, 0, 4),
        "unknown": pack(">BBBI8sIB", 17, 0, 1, 4096, bytes(8), 2, len(board)) + board,
        "confirm": pack(">B4sI", 5, update, 4),
        "confirmed": pack(">BBBBIIII", 16, 0, 0, 4, 2, 0, 0, 5),
        "installed": pack(">BBBI8sIB", 17, 1, 1, 4096, b"01234567", 2, len(board)) + board,
    }


def telemetry_vectors() -> dict[str, bytes]:
    """Encode the Sideband command map and the sensor bytes written by RGNode Metrics.h."""
    timestamp = 1_700_000_000.5
    fields = b"\x81\x09\x91\x81\x01\x92\xcb" + pack(">d", timestamp) + b"\xc2"
    # Time, battery and one custom sensor. RGNode always uses map16 for the metrics.
    sensors = (
        b"\x83\x01\xce" + pack(">I", int(timestamp))
        + b"\x04\x93\x58\xc3\xc0\xcc\xff\x91\x92\xa6rgnode\x92\xde\x00\x06"
        + b"\x02\xce" + pack(">I", 123_456)
        + b"\x03\xcd" + pack(">H", 4050)
        + b"\x04\xcd" + pack(">H", 0x321)
        + b"\x0b" + pack(">b", -17)
        + b"\x30\xce" + pack(">I", 0x020007)
        + b"\x31\xce" + pack(">I", 0xFFFFFFFF)
        + b"\xc0"
    )

    def unsigned(value):
        """Use the shortest MessagePack encoding for a nonnegative firmware metric."""
        if value <= 0x7F:
            return pack(">B", value)
        if value <= 0xFF:
            return b"\xcc" + pack(">B", value)
        if value <= 0xFFFF:
            return b"\xcd" + pack(">H", value)
        return b"\xce" + pack(">I", value)

    # RGNode 2.0.10 can send both counter groups after the route and update progress.
    metrics = {
        50: 2, 51: 0xABCD1234, 52: 3, 53: 65535, 54: 3, 55: 1,
        48: 0x02000A, 44: 3, 56: 130, 57: 512, 58: 16,
        70: 40, 71: 0xFFFFFFFF,
        59: 88000, 60: 4000, 61: 58, 62: 5, 63: 1200, 64: 222, 65: 850,
        66: 99, 67: 20, 68: 123456, 69: 33,
    }
    extended = (
        b"\x82\x01\xce" + pack(">I", int(timestamp))
        + b"\xcc\xff\x91\x92\xa6rgnode\x92\xde" + pack(">H", len(metrics))
        + b"".join(unsigned(key) + unsigned(value) for key, value in metrics.items())
        + b"\xc0"
    )
    return {"request": fields, "reply": sensors, "extended": extended}


def neighbour_vectors() -> dict[str, bytes]:
    """Independently encode the rgnb requests and two RadioNeighbours.h pages."""
    custom = b"\x82\xcc\xfb\xc4\x04rgnb\xcc\xfc\xc4\x02"
    reading = pack(">4B4bH", 97, 99, 110, 94, -17, -14, -26, 0, 1234)
    reading += (5).to_bytes(3, "big") + (70000).to_bytes(3, "big")
    direct = pack(">BBBB3sI", 0x11, 2, 16, 0, bytes(3), 86400)
    direct += bytes([1]) * 16 + bytes([0x81]) + reading + bytes([2]) * 16
    direct += bytes([1]) * 16 + bytes([2]) + bytes([255]) * 4 + bytes([128]) * 4
    direct += pack(">H", 1) + (10).to_bytes(3, "big") * 2
    relayed = pack(">BBBB3sIB", 0x12, 6, 32, 5, bytes(3), 86400, 1)
    relayed += bytes([3]) * 16 + bytes([4]) * 16 + bytes([3, 0x10]) + reading
    return {
        "setting": bytes((0x12, 0x66, 1, 1)),
        "direct_request": custom + bytes([1, 0]),
        "relayed_request": custom + bytes([2, 5]),
        "direct": direct,
        "relayed": relayed,
    }


if __name__ == "__main__":
    for label, sample in (("SAMPLE", vectors()), ("FIRMWARE", firmware_vectors()),
                          ("TELEMETRY", telemetry_vectors()), ("NEIGHBOURS", neighbour_vectors())):
        print(f"{label} = {{")
        for name, packet in sample.items():
            print(f'    "{name}": bytes.fromhex("{packet.hex()}"),')
        print("}")
