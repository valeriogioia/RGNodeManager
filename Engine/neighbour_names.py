"""Look up self-reported LXMF names for exact radio identities in the local Reticulum cache."""

import re
import time
import unicodedata
import LXMF
import RNS


def display_name(identity):
    """Use only the delivery or propagation announce belonging to this public identity."""
    raw = bytes.fromhex(identity)
    for aspect, decode in (("delivery", LXMF.display_name_from_app_data),
                           ("propagation", LXMF.pn_name_from_app_data)):
        try:
            address = RNS.Destination.hash(raw, "lxmf", aspect)
            peer = RNS.Identity.recall(address, _no_use=True)
            if peer is None or peer.hash != raw:
                continue
            data = peer.app_data
            if not isinstance(data, bytes) or not 1 <= len(data) <= 512:
                continue
            name = decode(data)
            if not isinstance(name, str) or any(unicodedata.category(c) in ("Cc", "Cf", "Zl", "Zp") for c in name):
                continue
            name = name.strip()
            if 1 <= len(name.encode("utf-8")) <= 96:
                return name
        except Exception:
            # An unrelated or malformed announce must never prevent a signed page from being read.
            continue
    return None


class Resolver:
    """Pace best-effort path requests independently of node transactions and telemetry."""

    def __init__(self):
        """Limit attempts across table refreshes and repeated visits within this session."""
        self.next_request = 0
        self.requested = {}

    def lookup(self, hashes):
        """Prefer cached names and ask for at most one missing delivery announce per interval."""
        if not isinstance(hashes, list) or not 1 <= len(hashes) <= 96 or not all(
                isinstance(value, str) and re.fullmatch("[0-9a-f]{32}", value) and value != "0" * 32
                for value in hashes):
            raise ValueError("Invalid neighbour identities.")
        unique = dict.fromkeys(hashes)
        names = {identity: name for identity in unique if (name := display_name(identity))}
        now = time.monotonic()
        if now >= self.next_request:
            self.requested = {key: expiry for key, expiry in self.requested.items() if expiry > now}
            for identity in unique:
                if identity in names or identity in self.requested:
                    continue
                self.requested[identity] = now + 1800
                self.next_request = now + 15
                try:
                    address = RNS.Destination.hash(bytes.fromhex(identity), "lxmf", "delivery")
                    RNS.Transport.request_path(address)
                except Exception:
                    # Missing names never suppress cached labels or cause unbounded retries.
                    pass
                break
        return names
