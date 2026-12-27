"""Estimate spacing for RGNode firmware pieces without disclosing path identities."""

import math
from dataclasses import dataclass

import protocol


@dataclass(frozen=True)
class Radio:
    """Parameters for a local RNode or an estimate of a gateway's last radio hop."""

    sf: int = 8
    bandwidth: int = 125000
    cr: int = 5
    percent: float = 5.0

    @classmethod
    def from_settings(cls, values):
        """Use only the selected board's validated settings, with a 5% maximum target."""
        limits = [5.0]
        for field in ("air15", "air60", "airTransit"):
            if field in values:
                limit = protocol.encode(field, values[field])[0] / 10
                if limit > 0:
                    limits.append(limit)
        return cls(sf=protocol.encode("sf", values.get("sf", "SF8"))[0],
                   bandwidth=protocol.BANDWIDTHS[values.get("bw", "125 kHz")],
                   cr=protocol.encode("cr", values.get("cr", "4/5"))[0],
                   percent=min(limits))

    def gap(self):
        """Estimate a full 483-byte LXMF transfer, split across two LoRa frames.

        Follow the RGNode updater's RNode packet model. Each frame has one
        header byte. A longer preamble covers at least 24 ms on fast radios.
        """
        symbol = (2 ** self.sf) / self.bandwidth
        preamble = max(18, math.ceil(0.024 / symbol))
        total = 0
        for size in (255, 483 + 2 - 255):
            groups = math.ceil((8 * size - 4 * self.sf + 44) / (4 * self.sf))
            total += preamble + 4.25 + 8 + groups * self.cr
        return total * symbol * 100 / self.percent


class Pacing:
    """Keep automatic radio spacing independent of retransmission backoff."""

    def __init__(self, radio, reviewed_route, radio_pacing):
        """An explicit IP-only choice applies only while the reviewed path stays unchanged."""
        self.radio = radio
        self.fast_route = reviewed_route if radio_pacing is False else None
        self.radio_gap = 0.0
        self.retry_gap = 0.05

    def observe(self, route):
        """Direct TCP is fast. A USB radio always uses its configured modem settings."""
        if route != self.fast_route:
            self.fast_route = None
        direct_tcp = route["connection"] == "tcp" and route["hops"] == 1
        fast = direct_tcp or (route == self.fast_route and route["connection"] != "lora")
        self.radio_gap = 0.0 if fast else self.radio.gap()

    def back_off(self):
        """Slow a repeated block without reducing the radio airtime interval."""
        self.retry_gap = min(1.0, self.retry_gap * 2)

    def success(self):
        """Recover gradually on forward progress while retaining the modem airtime floor."""
        self.retry_gap = max(0.05, self.retry_gap / 2)

    @property
    def gap(self):
        """Return the larger of radio spacing and loss backoff in seconds."""
        return max(self.retry_gap, self.radio_gap)

    @property
    def reply_window(self):
        """Allow long radio round trips before requesting a missing block report."""
        return max(15.0, min(300.0, 3 * self.gap))
