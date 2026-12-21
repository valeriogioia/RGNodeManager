"""Sideband telemetry fields used by RGNode and the earlier RTNode firmware."""

from io import BytesIO
import LXMF
from RNS.vendor import umsgpack

REQUEST = 0x01
BATTERY = 0x04
CUSTOM = 0xFF
MAX_PAYLOAD = 284  # Bytes left for the sensor data after the LXMF envelope.
METRICS = range(1, 50)  # Metrics.h in RGNode v2.0.7, including legacy version 42.
INTERVAL = 60
TIMEOUT = 120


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
    metrics = {
        str(number): value for number, value in values.items()
        if type(number) is int and number in METRICS and type(value) is int and -(1 << 63) <= value < (1 << 63)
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

    def accept(self, message, received):
        """Accept only the first fresh sample after the session checks both addresses and signature."""
        if self.result is not None or not self.started <= received <= self.deadline:
            return False
        if len(message.fields) != 1:
            return False
        field, payload = next(iter(message.fields.items()))
        if type(field) is not int or field != LXMF.FIELD_TELEMETRY:
            return False
        # The node has no wall clock. It adds its processing time to the request timestamp.
        timestamp = getattr(message, "timestamp", None)
        if type(timestamp) not in (int, float) or not self.timestamp <= timestamp <= self.timestamp + TIMEOUT:
            return False
        result = decode(payload)
        if result is None:
            return False
        self.result = dict(result, duration=received - self.started)
        return True
