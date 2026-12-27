"""Create a bounded, deterministic RGNode format-1 delta. No release private key enters this process."""

import base64
import hashlib
import lzma
import re
import uuid
from dataclasses import dataclass
from pathlib import Path

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
from RNS.vendor import umsgpack

import firmware
import protocol

MAX_IMAGE = 4 * 1024 * 1024
CONTEXT = b"RGNode firmware manifest 1\0"
INVALID = "The firmware files do not match the selected release. Check for updates again."


def digest(data):
    """Hash the exact input bytes, including any ESP image trailer."""
    return hashlib.sha256(data).digest()


def number(value):
    """Encode the signed variable-length integers used by detools sequential patches."""
    first = 0x40 if value < 0 else 0
    value = abs(value)
    units = bytearray([first | (value & 63)])
    value >>= 6
    while value:
        units[-1] |= 0x80
        units.append(value & 127)
        value >>= 7
    return units


def delta(base, target, cancelled):
    """Copy matching spans as zero differences, inserting changed bytes as literal runs.

    Index fixed-size anchors in the base so search time stays linear even for
    repeated or incompressible data. A record copies from the old cursor, adds
    literal bytes and seeks the old cursor to the start of the next match.
    """
    width = 32
    anchors = {base[i:i + width]: i for i in range(0, len(base) - width + 1, width)}
    patch = bytearray(b"\0") + number(len(target)) + b"\0"
    old = new = copied = 0
    cursor = 0
    while cursor <= len(target) - width:
        if cursor % 16384 == 0 and cancelled.is_set():
            raise InterruptedError
        chunk = target[cursor:cursor + width]
        match = cursor if base[cursor:cursor + width] == chunk else anchors.get(chunk)
        if match is None or (cursor == 0 and match != 0):
            cursor += 4
            continue
        if cursor:
            patch += number(copied) + bytes(copied)
            patch += number(cursor - new) + target[new:cursor] + number(match - old)
        copied = width
        while (match + copied + width <= len(base) and cursor + copied + width <= len(target)
               and base[match + copied:match + copied + width] == target[cursor + copied:cursor + copied + width]):
            copied += width
        old = match + copied
        new = cursor = cursor + copied
    patch += number(copied) + bytes(copied)
    patch += number(len(target) - new) + target[new:] + number(0)
    return bytes(patch)


def image(path, expected):
    """Read an app-only ESP32-S3 image and verify its GitHub asset digest and ESP trailer."""
    if path.is_symlink() or not path.is_file() or path.stat().st_size > MAX_IMAGE:
        raise protocol.ProtocolError(INVALID)
    with path.open("rb") as stream:
        data = stream.read(MAX_IMAGE + 1)
    if (not 80 <= len(data) <= MAX_IMAGE or data[0] != 0xe9 or data[12:14] != b"\x09\x00"
            or data[32:36] != b"\x32\x54\xcd\xab" or data[23] != 1
            or digest(data[:-32]) != data[-32:] or digest(data).hex() != expected):
        raise protocol.ProtocolError(INVALID)
    return data


@dataclass(frozen=True)
class Candidate:
    """Hold only a compressed patch and public metadata while awaiting a signature."""

    node: str
    fields: dict
    payload: bytes

    def summary(self):
        """Return the payload measurements needed to reconstruct the manifest on the Mac."""
        return dict(payloadSize=len(self.payload), patchSize=self.fields[11],
                    blocks=base64.b64encode(self.fields[13]).decode("ascii"))

    def verified_manifest(self, public, signature):
        """Verify the signature over our exact metadata before any update packets are sent."""
        body = umsgpack.packb(self.fields)
        try:
            key = Ed25519PublicKey.from_public_bytes(public)
            key.verify(signature, CONTEXT + digest(body))
        except (ValueError, InvalidSignature):
            raise protocol.ProtocolError("The firmware signature does not match this update.") from None
        return umsgpack.packb([body, digest(public)[:8], signature])


def prepare(session, request, progress):
    """Bind the delta to the selected node, running image and next sequence number."""
    info = firmware.inspect_node(session, progress)
    source = request["sourceDigest"]
    target = request["targetDigest"]
    tag = request["tag"]
    firmware.require_route(info["route"])
    progress(route=info["route"])
    if (info["board"] not in ("heltec_v4", "heltec_v4_r8") or info["board"] != request["board"]
            or info["state"] not in (0, 1, 2, 3, 4, 5, 8) or info["sequence"] + 1 != request["sequence"]
            or info["sequence"] >= 0xffffffff or info["imageHash"] != source[:16]
            or source == target or not re.fullmatch(r"v[0-9]{1,8}\.[0-9]{1,8}\.[0-9]{1,8}", tag)):
        raise protocol.ProtocolError("The node or its firmware changed. Check for updates again.")
    progress(message="Preparing the firmware difference on this Mac…")
    folder = Path("firmware-" + str(uuid.UUID(request["id"])))
    if folder.is_symlink():
        raise protocol.ProtocolError(INVALID)
    base = image(folder / "base.bin", source)
    new = image(folder / "new.bin", target)
    if len(base) != info["imageSize"]:
        raise protocol.ProtocolError(INVALID)
    patch = delta(base, new, session.cancelled)
    payload = lzma.compress(patch, format=lzma.FORMAT_XZ, check=lzma.CHECK_CRC32,
                            filters=[dict(id=lzma.FILTER_LZMA2, preset=6, dict_size=65536)])
    if session.cancelled.is_set():
        raise InterruptedError
    hashes = b"".join(digest(payload[i:i + 4096])[:16] for i in range(0, len(payload), 4096))
    fields = {
        1: 1, 2: request["sequence"], 3: info["board"], 4: tag, 5: len(new), 6: digest(new),
        7: len(base), 8: digest(base), 9: 1, 10: len(payload), 11: len(patch), 12: 4096, 13: hashes,
    }
    if len(umsgpack.packb(fields)) + 80 > 8185:
        raise protocol.ProtocolError("The difference is too large to install over LXMF.")
    return Candidate(request["node"], fields, payload)


def send(session, request, progress, candidate):
    """Consume only a prepared update for this destination with a valid local signature."""
    if candidate is None or request["node"] != candidate.node:
        raise protocol.ProtocolError("Check for updates again before installing firmware.")
    fields = candidate.fields
    manifest = candidate.verified_manifest(base64.b64decode(request["publicKey"], validate=True),
                                           base64.b64decode(request["signature"], validate=True))
    firmware.install(session, progress, manifest, candidate.payload, fields[3], fields[2], fields[6], fields[5],
                     reviewed_route=request.get("reviewedRoute"), radio_pacing=request.get("radioPacing", True),
                     replace_update_id=request.get("replaceUpdateID"))
