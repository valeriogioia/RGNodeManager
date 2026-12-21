"""Offline release key interoperability and input validation tests."""

import base64
import os
import unittest

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ed25519, x25519

import release_key


class ReleaseKeyTests(unittest.TestCase):
    """Use only fresh, in-memory test credentials."""

    def setUp(self):
        """Generate a unique passphrase for each test."""
        self.password = os.urandom(24).hex()

    def test_roundtrip(self):
        """Read a generated backup in the format expected by rgnode_bundle.py."""
        request = dict(operation="generate", password=self.password)
        result = release_key.process(request)
        self.assertEqual(set(result), {"publicKey", "backup"})
        other = release_key.process(request)
        self.assertNotEqual(result["publicKey"], other["publicKey"])
        pem = base64.b64decode(result["backup"])
        key = serialization.load_pem_private_key(pem, password=self.password.encode())
        self.assertIsInstance(key, ed25519.Ed25519PrivateKey)
        self.assertEqual(key.public_key().public_bytes_raw().hex(), result["publicKey"])
        with self.assertRaises(TypeError):
            serialization.load_pem_private_key(pem, password=None)

    def test_restore(self):
        """Restore an independent encrypted Ed25519 PEM without returning private material."""
        key = ed25519.Ed25519PrivateKey.generate()
        pem = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                serialization.BestAvailableEncryption(self.password.encode()))
        request = dict(operation="restore", password=self.password, backup=base64.b64encode(pem))
        self.assertEqual(release_key.process(request), {"publicKey": key.public_key().public_bytes_raw().hex()})
        with self.assertRaises(ValueError):
            release_key.process(request | {"password": os.urandom(20).hex()})

    def test_signing_opt_in(self):
        """Only explicit boolean opt-in permits offline signing on creation or import."""
        request = dict(operation="generate", password=self.password, forSigning=True)
        created = release_key.process(request)
        seed = base64.b64decode(created["seed"], validate=True)
        signer = ed25519.Ed25519PrivateKey.from_private_bytes(seed)
        self.assertEqual(signer.public_key().public_bytes_raw().hex(), created["publicKey"])
        restore = dict(operation="restore", password=self.password, backup=created["backup"])
        for value in (False, None, "true", 1):
            self.assertNotIn("seed", release_key.process(restore | {"forSigning": value}))
        restored = release_key.process(restore | {"forSigning": True})
        self.assertEqual(set(restored), {"seed", "publicKey"})
        self.assertEqual(restored["seed"], created["seed"])
        with self.assertRaises(ValueError):
            release_key.process(restore | {"forSigning": True, "password": os.urandom(20).hex()})

    def test_reject_other_material(self):
        """Require one encrypted signing key and reject password-free or invalid input."""
        for algo in (serialization.NoEncryption(), serialization.BestAvailableEncryption(self.password.encode())):
            key = x25519.X25519PrivateKey.generate()
            pem = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, algo)
            for blob in (pem, pem + pem, pem[:30], b"x" * 4097):
                with self.assertRaises(ValueError):
                    release_key.unlock(blob, self.password.encode())
        for password in ("", " " * 16, "x" * 11, "\0" * 16, "x" * 1024):
            with self.assertRaises(ValueError):
                release_key.process(dict(operation="generate", password=password))
