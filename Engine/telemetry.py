"""Sideband telemetry fields used by RGNode and the earlier RTNode firmware."""

from io import BytesIO
import LXMF
from RNS.vendor import umsgpack

REQUEST = 0x01
BATTERY = 0x04
CUSTOM = 0xFF
MAX_PAYLOAD = 284  # Bytes left for the sensor data after the LXMF envelope.
INTERVAL = 60
TIMEOUT = 120

# Preserve the legacy signed values, including the old firmware version at 42.
# The newer fields follow Metrics.h, TelemetryResponder.h and FwReceiver.h.
UINT32 = range(1 << 32)
METRICS = {
    **dict.fromkeys(range(1, 50), range(-(1 << 63), 1 << 63)),
    50: range(256),       # Route hops
    51: UINT32,           # Next-hop prefix, zero for a direct neighbour
    52: range(1, 5),      # LoRa, WAN, LAN, Bluetooth. Unknown sides are omitted.
    53: range(1 << 16),   # Announce age in minutes, saturated at 65535
    54: UINT32,           # Unacknowledged replies
    55: UINT32,           # Route doubts
    56: range(513),       # Stored firmware blocks
    57: range(1, 513),    # Total firmware blocks
    58: range(17),        # Pieces stored for the current block
    **dict.fromkeys(range(59, 72), UINT32),  # Network and radio counters
}


def request_fields(timestamp):
    """Request a single sample with the same arguments as RGNode's collector."""
    return {LXMF.FIELD_COMMANDS: [{REQUEST: [timestamp, False]}]}


def decode(data):
    """Read one bounded MessagePack object and return raw, recognized integer metrics."""
    if not isinstance(data, bytes) or not 1 <= len(data) <= MAX_PAYLOAD:
        return None
    stream = BytesIO(data)
    try:
        sensors = umsgpack.unpack(stream)
    except Exception:
        # Malformed maps, extensions or deep nesting may also raise Python errors.
        return None
    if stream.read(1) or not isinstance(sensors, dict):
        return None
    sensors = {key: value for key, value in sensors.items() if type(key) is int}
    custom = sensors.get(CUSTOM)
    if not isinstance(custom, list):
        return None
    values = None
    for entry in custom:
        if not isinstance(entry, list) or len(entry) != 2 or entry[0] not in ("rgnode", "rtnode"):
            continue
        pair = entry[1]
        if values is not None or not isinstance(pair, list) or not pair or not isinstance(pair[0], dict):
            return None
        values = pair[0]
    if not values:
        return None
    # Counter groups may alternate. Keep only the fields present in this reply.
    metrics = {
        str(number): value for number, value in values.items()
        if type(number) is int and type(value) is int and value in METRICS.get(number, ())
    }
    if not metrics:
        return None
    result = {"telemetry": metrics}
    battery = sensors.get(BATTERY)
    if isinstance(battery, list) and battery and type(battery[0]) in (int, float) and 0 <= battery[0] <= 100:
        result["batteryPercent"] = float(battery[0])
    return result


class Pending:
    """Correlate one authenticated reply with the current request and its receive window."""

    def __init__(self, timestamp, started):
        """Track the signed LXMF time separately from the monotonic timeout."""
        self.timestamp = timestamp
        self.started = started
        self.deadline = started + TIMEOUT
        self.result = None
        self.error = None

    def decode_fields(self, fields, timestamp):
        """Accept only the Sideband sensor packet for an ordinary telemetry request."""
        if len(fields) != 1:
            return None
        field, payload = next(iter(fields.items()))
        if type(field) is not int or field != LXMF.FIELD_TELEMETRY:
            return None
        return decode(payload)

    def accept(self, message, received):
        """Correlate one reply after the session checks both addresses and the signature."""
        if self.result is not None or self.error or not self.started <= received <= self.deadline:
            return False
        # The node adds processing time to the request timestamp. Allow one second for rounding.
        timestamp = getattr(message, "timestamp", None)
        latest = self.timestamp + min(TIMEOUT, received - self.started + 1)
        if type(timestamp) not in (int, float) or not self.timestamp <= timestamp <= latest:
            return False
        result = self.decode_fields(message.fields, timestamp)
        if result is None:
            return self.error is not None
        self.result = dict(result, duration=received - self.started)
        return True
