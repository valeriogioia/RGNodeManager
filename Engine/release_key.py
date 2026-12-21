"""Generate and recover RGNode Ed25519 keys without loading any network services."""

import base64
import json
import sys

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey


def unlock(pem: bytes, password: bytes) -> Ed25519PrivateKey:
    """Accept only a single encrypted PKCS#8 private key of the expected type."""
    if not (0 < len(pem) <= 4096 and pem.startswith(b"-----BEGIN ENCRYPTED PRIVATE KEY-----")
            and pem.rstrip().endswith(b"-----END ENCRYPTED PRIVATE KEY-----")
            and pem.count(b"-----BEGIN ") == 1):
        raise ValueError
    key = serialization.load_pem_private_key(pem, password=password)
    if not isinstance(key, Ed25519PrivateKey):
        raise ValueError
    return key


def process(request: dict) -> dict:
    """Return public information by default. Local signing must request the seed explicitly."""
    password = request["password"].encode("utf-8")
    if not 1 <= len(password) <= 1023 or b"\0" in password:
        raise ValueError
    result = {}
    if request["operation"] == "generate":
        if len(request["password"].strip()) < 12:
            raise ValueError
        key = Ed25519PrivateKey.generate()
        pem = key.private_bytes(
            serialization.Encoding.PEM,
            serialization.PrivateFormat.PKCS8,
            serialization.BestAvailableEncryption(password),
        )
        if unlock(pem, password).public_key() != key.public_key():
            raise ValueError
        result["backup"] = base64.b64encode(pem).decode("ascii")
    elif request["operation"] == "restore":
        key = unlock(base64.b64decode(request["backup"], validate=True), password)
    else:
        raise ValueError
    result["publicKey"] = key.public_key().public_bytes_raw().hex()
    if request.get("forSigning") is True:
        result["seed"] = base64.b64encode(key.private_bytes_raw()).decode("ascii")
    return result


def main() -> int:
    """Handle a bounded pipe request once. Never emit a diagnostic with input data."""
    try:
        data = sys.stdin.buffer.read(16385)
        if not 0 < len(data) <= 16384:
            return 1
        result = process(json.loads(data))
        sys.stdout.buffer.write(json.dumps(result).encode("ascii"))
        return 0
    except Exception:
        return 1
