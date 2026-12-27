"""Check the firmware preparation and signing boundaries without a board, network or live keys."""

import base64
import io
import lzma
import os
import tempfile
import threading
import unittest
import uuid
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from RNS.vendor import umsgpack

import engine
import firmware_bundle as bundle
import protocol


def synthetic_image(seed):
    """Build synthetic ESP application headers and a matching digest trailer."""
    header = bytearray(48)
    header[0] = 0xe9
    header[12] = 9
    header[23] = 1
    header[32:36] = b"\x32\x54\xcd\xab"
    data = bytes(header) + seed
    return data + bundle.digest(data)


def unpack_delta(base, data):
    """Independently apply a simple sequential patch, checking bounds and full consumption."""
    stream = io.BytesIO(data)

    def number():
        """Decode a signed detools offset, including backward seeks."""
        first = byte = stream.read(1)[0]
        value, shift = first & 63, 6
        while byte & 128:
            byte = stream.read(1)[0]
            value |= (byte & 127) << shift
            shift += 7
        return -value if first & 64 else value

    if stream.read(1) != b"\0":
        raise ValueError
    size = number()
    if number() != 0:
        raise ValueError
    result = bytearray()
    position = 0
    while len(result) < size:
        copy = number()
        if not 0 <= position <= position + copy <= len(base) or any(stream.read(copy)):
            raise ValueError
        result += base[position:position + copy]
        result += stream.read(number())
        position += copy + number()
    if len(result) != size or stream.read():
        raise ValueError
    return bytes(result)


class BundleTests(unittest.TestCase):
    """Use a temporary private working directory and an isolated helper session."""

    def setUp(self):
        """Create two test images and a synthetic authenticated node response."""
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(folder.name)
        self.base = synthetic_image(bytes(range(256)) * 30)
        self.target = synthetic_image(self.base[2112:7400] + bytes(524) + self.base[64:640] + b"tail")
        identifier = str(uuid.uuid4())
        self.folder = Path("firmware-" + identifier)
        self.folder.mkdir()
        (self.folder / "base.bin").write_bytes(self.base)
        (self.folder / "new.bin").write_bytes(self.target)
        self.session = SimpleNamespace(select=Mock(), cancelled=threading.Event())
        self.request = dict(op="firmwarePrepare", id=identifier, node="example", board="heltec_v4",
                            sourceDigest=bundle.digest(self.base).hex(), targetDigest=bundle.digest(self.target).hex(),
                            tag="v2.0.10", sequence=2)
        self.info = dict(board="heltec_v4", sequence=1, state=0, route={"connection": "tcp", "hops": 2},
                         imageHash=self.request["sourceDigest"][:16], imageSize=len(self.base))

    def prepare(self):
        """Run the same dispatcher used by the app and stub only the read-only status call."""
        with patch.object(bundle.firmware, "inspect_node", return_value=self.info):
            return engine.execute(self.session, self.request, self.session.cancelled, Mock())

    def test_signed_delta(self):
        """Verify compression, signature, block hashes, identity binding and single-use delivery."""
        reply = self.prepare()
        self.assertEqual(reply["event"], "done")
        candidate = self.session.candidate
        self.assertEqual(reply["patch"]["payloadSize"], len(candidate.payload))
        decoder = lzma.LZMADecompressor()
        data = decoder.decompress(candidate.payload)
        self.assertEqual(decoder.check, lzma.CHECK_CRC32)
        self.assertTrue(decoder.eof and not decoder.unused_data)
        self.assertEqual(len(data), candidate.fields[11])
        self.assertEqual(unpack_delta(self.base, data), self.target)
        self.assertEqual(candidate.fields[13], bundle.digest(candidate.payload)[:16])
        key = Ed25519PrivateKey.generate()
        public = key.public_key().public_bytes_raw()
        signature = key.sign(bundle.CONTEXT + bundle.digest(umsgpack.packb(candidate.fields)))
        request = dict(op="firmwareInstall", node="example", publicKey=base64.b64encode(public).decode(),
                       signature=base64.b64encode(signature).decode())
        with patch.object(bundle.firmware, "install") as install:
            result = engine.execute(self.session, request, self.session.cancelled, Mock())
            self.assertEqual(result["event"], "done")
            body, key_id, sig = umsgpack.unpackb(install.call_args.args[2])
            self.assertEqual(umsgpack.unpackb(body), candidate.fields)
            self.assertEqual(key_id, bundle.digest(public)[:8])
            key.public_key().verify(sig, bundle.CONTEXT + bundle.digest(body))
            for invalid in [request, request | dict(node="another"), request | dict(signature="AAAA")]:
                if invalid != request:
                    self.prepare()
                result = engine.execute(self.session, invalid, self.session.cancelled, Mock())
                self.assertEqual(result["event"], "error")
            install.assert_called_once()

    def test_replacement_after_signature_verification(self):
        """Only forward the confirmed ID for the candidate's authenticated node and signature."""
        self.prepare()
        fields = self.session.candidate.fields
        key = Ed25519PrivateKey.generate()
        signature = key.sign(bundle.CONTEXT + bundle.digest(umsgpack.packb(fields)))
        command = dict(op="firmwareInstall", node="example", replaceUpdateID="0123abcd",
                       publicKey=base64.b64encode(key.public_key().public_bytes_raw()).decode(),
                       signature=base64.b64encode(signature).decode())
        with patch.object(bundle.firmware, "install") as install:
            for request in (command | {"node": "another"}, command | {"signature": "AAAA"}):
                result = engine.execute(self.session, request, self.session.cancelled, Mock())
                self.assertEqual(result["event"], "error")
                install.assert_not_called()
                self.prepare()
            result = engine.execute(self.session, command, self.session.cancelled, Mock())
            self.assertEqual(result["event"], "done")
            install.assert_called_once()
            self.assertEqual(install.call_args.kwargs["replace_update_id"], "0123abcd")

    def test_refuse_wrong_base_or_asset(self):
        """Reject a changed node, missing route, malformed app, symlink or unrelated image."""
        original = self.info
        for changes in (dict(imageHash="00" * 8), dict(board="heltec_v4_r8"),
                        dict(route={"connection": "unknown", "hops": 0}),
                        dict(sequence=2), dict(imageSize=0), dict(state=7)):
            self.info = original | changes
            self.assertEqual(self.prepare()["event"], "error")
        self.info = original
        path = self.folder / "new.bin"
        path.unlink()
        path.symlink_to("base.bin")
        self.assertEqual(self.prepare()["event"], "error")
        path.unlink()
        for data in (b"", bytes(1024), self.target[:-1], self.base):
            path.write_bytes(data)
            self.request["targetDigest"] = bundle.digest(data).hex()
            self.assertEqual(self.prepare()["event"], "error")
            self.assertIsNone(self.session.candidate)

    def test_delta_roundtrip(self):
        """Cover short tails, moved spans, new literals, repeated bytes and backward offsets."""
        for data in (self.base[:1], self.base, self.base[-128:] + self.base[:1024], bytes(4096),
                     self.target, self.base * 2 + b"!", os.urandom(80_000)):
            patch_data = bundle.delta(self.base, data, self.session.cancelled)
            self.assertEqual(unpack_delta(self.base, patch_data), data)
        self.session.cancelled.set()
        with self.assertRaises(InterruptedError):
            bundle.delta(self.base, self.target, self.session.cancelled)

    def test_recheck_route_at_transmission(self):
        """Reject a vanished route before a mutation, including an automatic retry."""
        session = engine.Session.__new__(engine.Session)
        session.firmware_route = Mock(return_value={"connection": "unknown", "hops": 0})
        for kind in (1, 2, 0x82, 4, 5):
            with self.assertRaises(protocol.ProtocolError):
                session.transmit(bytes([kind]))

    def test_route_metadata(self):
        """Classify the local interface without claiming to know the rest of the route."""
        session = engine.Session.__new__(engine.Session)
        session.node = SimpleNamespace(hash=bytes(16))
        transport = engine.RNS.Transport
        interface = Mock(spec=engine.TCPClientInterface, online=True)
        unavailable = dict(connection="unknown", hops=0)
        with (patch.object(transport, "hops_to", return_value=2) as hops,
              patch.object(transport, "next_hop_interface", return_value=interface) as first,
              patch.object(transport, "has_path", return_value=True) as known):
            session.mode = "TCP servers"
            self.assertEqual(session.firmware_route(), dict(connection="tcp", hops=2))
            known.return_value = False
            self.assertEqual(session.firmware_route(), unavailable)
            known.return_value = True
            interface.online = False
            self.assertEqual(session.firmware_route(), unavailable)
            interface.online = True
            first.return_value = None
            self.assertEqual(session.firmware_route(), unavailable)
            first.return_value = SimpleNamespace(online=True)
            session.mode = "Local instance"
            hops.return_value = 0
            self.assertEqual(session.firmware_route(), dict(connection="local", hops=0))
            session.mode = "LoRa USB"
            hops.return_value = 1
            self.assertEqual(session.firmware_route(), dict(connection="lora", hops=1))
            for invalid in (-1, 256, None, True):
                hops.return_value = invalid
                self.assertEqual(session.firmware_route(), unavailable)
