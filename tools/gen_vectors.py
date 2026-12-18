"""Generate deterministic RGNode application messages for Engine/test_protocol.py.

The examples use the public RGNode custom-data layout with synthetic counters.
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


if __name__ == "__main__":
    print("SAMPLE = {")
    for name, packet in vectors().items():
        print(f'    "{name}": bytes.fromhex("{packet.hex()}"),')
    print("}")
