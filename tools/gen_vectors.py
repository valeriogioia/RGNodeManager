"""Generate deterministic RGNode frames for the settings, firmware and telemetry tests.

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
    return {"request": fields, "reply": sensors}


if __name__ == "__main__":
    for label, sample in (("SAMPLE", vectors()), ("FIRMWARE", firmware_vectors()), ("TELEMETRY", telemetry_vectors())):
        print(f"{label} = {{")
        for name, packet in sample.items():
            print(f'    "{name}": bytes.fromhex("{packet.hex()}"),')
        print("}")
