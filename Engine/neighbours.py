"""One authenticated page of RGNode's radio observations (RadioNeighbours.h)."""

from struct import Struct
import protocol
import telemetry

TYPE_FIELD = 0xFB
DATA_FIELD = 0xFC
CUSTOM_TYPE = b"rgnb"
KINDS = {"direct": 0x01, "relayed": 0x02}
CAPACITY = {"direct": 16, "relayed": 32}
MEDIA = {1: "LoRa", 2: "Bluetooth"}
HEADER = Struct(">BBBB3sI")
SIGNAL = Struct(">4B4bH3s3s")
MAX_PAYLOAD = 275


def request_fields(table, offset):
    """Match the official collector's two-byte request, including a zero offset."""
    if (not isinstance(table, str) or table not in KINDS or type(offset) is not int
            or not 0 <= offset < CAPACITY[table]):
        raise protocol.ProtocolError("Invalid radio neighbours request.")
    return {TYPE_FIELD: CUSTOM_TYPE, DATA_FIELD: bytes((KINDS[table], offset))}


def _identity(data, position):
    """Read a complete, nonempty identity hash, never a partial or missing value."""
    raw = data[position:position + 16]
    if len(raw) != 16 or not any(raw):
        raise ValueError("Invalid radio identity.")
    return raw.hex()


def decode(data, timestamp):
    """Validate one bounded page and reconstruct observation times from the signed reply time."""
    if (not isinstance(data, bytes) or not HEADER.size <= len(data) <= MAX_PAYLOAD
            or type(timestamp) not in (int, float) or not 0 <= timestamp < 2 ** 53):
        raise ValueError("Invalid radio page.")
    kind, total, capacity, offset, evicted, age = HEADER.unpack_from(data)
    if kind not in (0x11, 0x12):
        raise ValueError("Unknown table.")
    relayed = kind == 0x12
    table = "relayed" if relayed else "direct"
    if capacity != CAPACITY[table] or total > capacity or offset > total or offset >= capacity or age > timestamp:
        raise ValueError("Invalid table bounds.")
    position = HEADER.size
    relays = []
    if relayed:
        if position >= len(data) or data[position] > min(15, total - offset):
            raise ValueError("Invalid relay count.")
        count = data[position]
        position += 1
        for _ in range(count):
            relays.append(_identity(data, position))
            position += 16
        if len(set(relays)) != count:
            raise ValueError("Duplicate relay.")

    entries = []
    seen = set()
    while position < len(data):
        if len(entries) >= total - offset or position + 17 + int(relayed) + SIGNAL.size > len(data):
            raise ValueError("Truncated or unexpected observation.")
        identity = _identity(data, position)
        position += 16
        relay = device = None
        hops = 1
        if relayed:
            hops, flags = data[position:position + 2]
            position += 2
            if hops < 2 or flags & 15 >= len(relays):
                raise ValueError("Invalid relayed observation.")
            medium = flags >> 4
            relay = relays[flags & 15]
        else:
            flags = data[position]
            position += 1
            medium = flags & 0x7F
        key = (identity, medium, relay)
        if medium not in MEDIA or key in seen:
            raise ValueError("Invalid medium or duplicate observation.")
        seen.add(key)
        *signal, samples, last, first = SIGNAL.unpack_from(data, position)
        position += SIGNAL.size
        if not relayed and flags & 0x80:
            device = _identity(data, position)
            position += 16

        first_age = int.from_bytes(first, "big")
        last_age = int.from_bytes(last, "big")
        if not samples or not last_age <= first_age <= timestamp:
            raise ValueError("Invalid observation times or sample count.")
        rssi = [None if value == 0xFF else -value for value in signal[:4]]
        snr = [None if value == -128 else value / 4 for value in signal[4:]]
        if medium == 2 and any(value is not None for value in snr):
            raise ValueError("Unexpected Bluetooth SNR.")
        entries.append(dict(identity=identity, medium=MEDIA[medium], hops=hops, relay=relay, device=device,
                            rssi=rssi, snr=snr, samples=samples, first=timestamp - first_age,
                            last=timestamp - last_age))
    # The firmware fills each page until the next row cannot fit. Even a new relay
    # or a direct row naming its device adds at most one more 16-byte hash.
    largest_row = 16 + 1 + int(relayed) + SIGNAL.size + 16
    if offset + len(entries) < total and len(data) + largest_row <= MAX_PAYLOAD:
        raise ValueError("Missing observations.")
    if relayed and {entry["relay"] for entry in entries} != set(relays):
        raise ValueError("Unused relay.")
    return dict(table=table, total=total, capacity=capacity, offset=offset, evicted=int.from_bytes(evicted, "big"),
                time=timestamp, since=timestamp - age, entries=entries)


class Pending(telemetry.Pending):
    """Bind the signed response to the requested table, offset and time window."""

    def __init__(self, timestamp, started, table, offset):
        """Begin a single page after the request fields have been validated."""
        super().__init__(timestamp, started)
        self.kind = KINDS[table] | 0x10
        self.offset = offset

    def decode_fields(self, fields, timestamp):
        """Ignore unrelated traffic and surface malformed, authenticated replies to this request."""
        if fields.get(TYPE_FIELD) not in (CUSTOM_TYPE, "rgnb"):
            return None
        data = fields.get(DATA_FIELD)
        if isinstance(data, bytes):
            if data and data[0] != self.kind:
                return None
            if len(data) >= 4 and data[3] != self.offset:
                return None
        try:
            if len(fields) != 2 or any(type(key) is not int for key in fields):
                raise ValueError("Invalid LXMF fields.")
            return {"neighbours": decode(data, timestamp)}
        except ValueError:
            self.error = "Malformed radio neighbours reply from the node."
            return None
