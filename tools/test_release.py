"""Exercise the release CLI in disposable Git repositories without network access."""

import base64
import hashlib
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path


class ReleaseTests(unittest.TestCase):
    """Keep tag, commit, version and archive tests independent of the actual checkout."""

    def setUp(self):
        """Install the tool in an isolated project with synthetic release history."""
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name) / "project"
        self.root.mkdir()
        home = self.root.parent / "home"
        home.mkdir()
        self.publisher = home / "Library/Application Support/RGNode Manager Publishing"
        self.signer = self.publisher / "UpdateSigner"
        self.cache = self.publisher / "Ed25519.pub"
        self.env = {name: value for name, value in os.environ.items() if not name.startswith("GIT_")}
        self.env.update(HOME=str(home), PYTHONDONTWRITEBYTECODE="1", GIT_CONFIG_NOSYSTEM="1",
                        GIT_CONFIG_GLOBAL=os.devnull, GIT_TERMINAL_PROMPT="0")
        self.git("init", "-b", "main")
        self.git("config", "user.name", "Release Tests")
        self.git("config", "user.email", "test@example.invalid")
        tools = self.root / "tools"
        tools.mkdir()
        shutil.copyfile(Path(__file__).with_name("release.py"), tools / "release.py")
        self.plist = tools / "Info.plist"
        self.plist.write_bytes(plistlib.dumps({
            "CFBundleShortVersionString": "0.2.9",
            "CFBundleVersion": "9",
            "CFBundleIdentifier": "example.test",
        }))
        self.log = self.root / "CHANGELOG.md"
        self.log.write_text("# Changelog\n\n## Unreleased\n\n## 0.2.9\n\nPrevious notes.\n")
        (self.root / ".gitignore").write_text("dist/\n")
        self.git("add", ".")
        self.git("commit", "-m", "Original")
        self.git("tag", "v0.2.9")
        self.change("New feature")

    def git(self, *args):
        """Run Git with all persistent configuration confined to the fixture."""
        return subprocess.check_output(["git", *args], cwd=self.root, env=self.env, text=True).strip()

    def change(self, title):
        """Commit a pending changelog entry in the fixture."""
        self.log.write_text(self.log.read_text().replace("## Unreleased", f"## Unreleased\n\n### {title}"))
        self.git("commit", "-am", title)

    def cli(self, *args, success=True):
        """Check the command's exit status and return the user-facing result."""
        result = subprocess.run([sys.executable, "tools/release.py", *args], cwd=self.root,
                                env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0 if success else 1, result.stdout + result.stderr)
        self.assertNotIn("Traceback", result.stderr)
        return result.stdout.strip() if success else result.stderr.strip()

    def test_prepare_build_and_tag_earlier_commit(self):
        """Include late fixes, preserve history and tag the exact candidate."""
        self.assertIn("v0.2.9", self.cli("status"))
        self.assertIn("New feature", self.cli("status"))
        self.cli("prepare", "0.2.10", "--date", "2027-01-19")
        self.assertIn("## Unreleased\n\n## 0.2.10 - 2027-01-19", self.log.read_text())
        self.assertEqual(self.cli("notes", "0.2.9"), "Previous notes.")
        self.assertIn("Nothing under", self.cli("prepare", "0.3.0", success=False))
        self.change("Late fix")
        self.assertIn("Unreleased", self.cli("tag", success=False))
        self.cli("build")
        fields = plistlib.loads(self.plist.read_bytes())
        self.assertEqual(fields["CFBundleShortVersionString"], "0.2.10")
        self.assertEqual(fields["CFBundleVersion"], "11")
        self.assertEqual(fields["CFBundleIdentifier"], "example.test")
        expected = "### Late fix\n\n### New feature"
        self.assertEqual(self.cli("notes"), expected)
        candidate = self.git("rev-parse", "HEAD")
        self.change("Future work")
        commands = self.cli("tag", "--commit", candidate)
        self.assertIn("--verify-tag --latest", commands)
        self.assertIn("/RGNode-Manager-macOS-arm64.zip ", commands)
        self.assertIn("/RGNode-Manager-macOS-arm64.zip.sig ", commands)
        self.assertIn("/SHA256SUMS.txt ", commands)
        self.assertEqual(self.git("cat-file", "-t", "refs/tags/v0.2.10"), "tag")
        self.assertEqual(self.git("rev-parse", "v0.2.10^{commit}"), candidate)
        self.assertEqual(self.cli("notes", "--commit", "v0.2.10"), expected)
        self.assertIn("already exists", self.cli("tag", "--commit", candidate, success=False))
        self.assertIn("already exists", self.cli("build", success=False))
        self.assertEqual(self.git("status", "--porcelain"), "")

    def test_guards_and_preview(self):
        """Ensure validation, previews and manual commits never change Git history."""
        head = self.git("rev-parse", "HEAD")
        for version in ("0.2.8", "0.2", "0.2.09", "0.2.9", "0.3.0-beta"):
            self.cli("prepare", version, success=False)
        self.cli("prepare", "0.3.0", "--date", "2027-02-29", success=False)
        self.git("checkout", "-q", "-b", "experiment")
        self.cli("prepare", "0.3.0", success=False)
        preview = self.cli("prepare", "0.3.0", "--any-branch", "--dry-run")
        self.assertIn("+## 0.3.0", preview)
        self.assertEqual(self.git("status", "--porcelain"), "")
        self.git("checkout", "-q", "-b", "release/0.3")
        self.cli("prepare", "0.3.0", "--no-commit")
        self.assertIn("0.3.0", self.plist.read_text())
        self.assertIn("working tree", self.cli("build", success=False))
        self.assertEqual(self.git("rev-parse", "HEAD"), head)

    def test_corrupt_notes_and_explicit_empty_version(self):
        """Reject malformed changelogs and allow an explicitly empty release."""
        self.log.write_text("# Changelog\n\n## Unreleased\n")
        self.git("commit", "-am", "Empty")
        self.cli("prepare", "0.3.0", "--allow-empty")
        self.assertEqual(self.cli("notes"), "")
        self.log.write_text(self.log.read_text() + "\n## Unreleased\n")
        self.assertIn("Duplicate", self.cli("build", "--dry-run", success=False))
        self.log.write_text("# Changelog\n\n## 0.3.0\n\nNotes\n")
        self.assertIn("Unreleased", self.cli("build", "--dry-run", success=False))

    def fake_signer(self):
        """Return synthetic public data and record the CLI inputs in a deterministic test digest."""
        self.publisher.mkdir(parents=True)
        self.signer.write_text(
            "#!/usr/bin/env python3\n"
            "import base64, hashlib, sys\n"
            "pin = base64.b64encode(bytes(range(32))).decode()\n"
            "if sys.argv[1] == 'setup':\n"
            "    print(pin)\n"
            "else:\n"
            "    assert sys.argv[1:3] == ['sign', pin]\n"
            "    print(base64.b64encode(hashlib.sha512(' '.join(sys.argv[3:]).encode()).digest()).decode())\n"
        )
        self.signer.chmod(0o700)

    def test_setup_keeps_existing_pin(self):
        """Recover the same public key, reject changed pins and leave source files untouched."""
        self.fake_signer()
        self.cli("setup")
        self.assertEqual(self.cache.read_bytes(), base64.b64encode(bytes(range(32))) + b"\n")
        self.cli("setup")
        different = base64.b64encode(bytes(range(1, 33))) + b"\n"
        self.cache.write_bytes(different)
        self.assertIn("differs", self.cli("setup", success=False))
        self.assertEqual(self.cache.read_bytes(), different)
        for invalid in (b"", b"bad", b"AA==\n", different + b"\n"):
            self.cache.write_bytes(invalid)
            self.assertIn("Invalid update public key", self.cli("setup", success=False))
            self.assertEqual(self.cache.read_bytes(), invalid)
        self.assertEqual(self.git("status", "--porcelain"), "")

    def package_tools(self):
        """Build a fixture archive using the real public key embedding function."""
        build = self.root / "tools/build.sh"
        verify = self.root / "tools/verify.sh"
        build.write_text(
            "#!/bin/sh\nset -eu\nmkdir -p dist\n"
            "python3 - <<'PY'\n"
            "import zipfile\n"
            "from pathlib import Path\n"
            "from tools.release import bundle_plist\n"
            "bundle_plist(Path('dist/Info.plist'))\n"
            "with zipfile.ZipFile('dist/RGNode-Manager.zip', 'w') as archive:\n"
            "    archive.write('dist/Info.plist', 'RGNode Manager.app/Contents/Info.plist')\n"
            "PY\n"
        )
        verify.write_text("#!/bin/sh\nexit 0\n")
        for script in (build, verify):
            script.chmod(0o755)
        self.git("add", "tools")
        self.git("commit", "-m", "Simulated package")
        self.cli("prepare", "0.3.0")
        return build, verify

    def test_package(self):
        """Require a passing verification and matching bundle before staging downloads."""
        build, verify = self.package_tools()
        self.fake_signer()
        self.assertIn("Missing update public key", self.cli("package", success=False))
        self.cli("setup")
        verify.write_text("#!/bin/sh\nexit 1\n")
        self.git("commit", "-am", "Fail verification")
        self.cli("package", success=False)
        packages = self.root / "dist/releases"
        self.assertFalse(packages.exists())
        verify.write_text("#!/bin/sh\nexit 0\n")
        build_text = build.read_text()
        build.write_text("#!/bin/sh\nexit 0\n")
        self.git("commit", "-am", "Keep an obsolete ZIP")
        self.cli("build")
        self.assertIn("differs", self.cli("package", success=False))
        self.assertEqual(list(packages.rglob("*.zip")), [])
        build.write_text(build_text)
        self.git("commit", "-am", "Build current archive")
        self.cli("package")
        archive, = packages.rglob("*.zip")
        self.assertEqual(archive.name, "RGNode-Manager-macOS-arm64.zip")
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        self.assertEqual(archive.with_name("SHA256SUMS.txt").read_text(), f"{digest}  {archive.name}\n")
        expected = hashlib.sha512(f"v0.3.0 {digest}".encode()).digest()
        self.assertEqual(archive.with_suffix(".zip.sig").read_bytes(), base64.b64encode(expected) + b"\n")
        self.assertNotIn("RGNodeUpdatePublicKey", plistlib.loads(self.plist.read_bytes()))
        self.assertIn("existing package", self.cli("package", success=False))

    def test_sign_final_zip(self):
        """Preserve final stapled bytes and reject unpinned apps, wrong keys and signer failures."""
        build, verify = self.package_tools()
        self.fake_signer()
        subprocess.run([str(build)], cwd=self.root, env=self.env, check=True)
        self.cli("setup")
        self.assertIn("ZIP update public key", self.cli("sign", success=False))
        pin = self.cache.read_bytes()
        self.cache.write_bytes(base64.b64encode(bytes(range(1, 33))) + b"\n")
        subprocess.run([str(build)], cwd=self.root, env=self.env, check=True)
        self.cache.write_bytes(pin)
        self.assertIn("ZIP update public key", self.cli("sign", success=False))
        subprocess.run([str(build)], cwd=self.root, env=self.env, check=True)
        source = self.root / "dist/RGNode-Manager.zip"
        original = source.read_bytes()
        source.write_bytes(b"")
        self.assertIn("nonempty ZIP", self.cli("sign", success=False))
        fields = plistlib.loads((self.root / "dist/Info.plist").read_bytes())
        fields["CFBundleIdentifier"] = "example.other"
        with zipfile.ZipFile(source, "w") as zipped:
            zipped.writestr("RGNode Manager.app/Contents/Info.plist", plistlib.dumps(fields))
        self.assertIn("ZIP app identity", self.cli("sign", success=False))
        source.write_bytes(original)
        with zipfile.ZipFile(source, "a") as zipped:
            zipped.writestr("ticket", b"simulated final notarization")
        stapled = source.read_bytes()
        signer = self.signer.read_text()
        self.signer.write_text("#!/bin/sh\necho 'AA=='\n")
        self.assertIn("Invalid update signature", self.cli("sign", success=False))
        self.signer.write_text("#!/bin/sh\nexit 1\n")
        self.cli("sign", success=False)
        self.signer.write_text(signer)
        verify.write_text("#!/bin/sh\necho changed >>dist/RGNode-Manager.zip\n")
        self.git("commit", "-am", "Mutate during verification")
        self.assertIn("ZIP changed", self.cli("sign", success=False))
        packages = self.root / "dist/releases"
        self.assertFalse(any(path.is_file() for path in packages.rglob("*")))
        verify.write_text("#!/bin/sh\nexit 0\n")
        self.git("commit", "-am", "Pass verification")
        source.write_bytes(stapled)
        self.cli("sign")
        archive, = packages.rglob("*.zip")
        self.assertEqual(archive.read_bytes(), stapled)
        digest = hashlib.sha256(stapled).hexdigest()
        expected = hashlib.sha512(f"v0.3.0 {digest}".encode()).digest()
        self.assertEqual(archive.with_suffix(".zip.sig").read_bytes(), base64.b64encode(expected) + b"\n")

    @unittest.skipUnless(sys.platform == "darwin", "Requires macOS CryptoKit")
    def test_signing_protocol(self):
        """Compile without Keychain access and verify the exact bytes with an in-memory key."""
        main = self.root / "main.swift"
        main.write_text(r'''
import CryptoKit
import Foundation

var key: UpdateSigner.Key?
let pin = try UpdateSigner.run(["setup"], read: { key }, insert: { key = $0 })
let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: pin)!)
let digest = String(repeating: "ab", count: 32)
let tag = "v12.3.4"

/// Verify that neither signing nor repeated setup inserts a replacement key.
func refuseInsert(_ replacement: UpdateSigner.Key) throws {
    fatalError("Unexpected key replacement")
}

let existing = try UpdateSigner.run(["setup", pin], read: { key }, insert: refuseInsert)
precondition(existing == pin)
let sign = ["sign", pin, tag, digest]
let result = try UpdateSigner.run(sign, read: { key }, insert: refuseInsert)
let signature = Data(base64Encoded: result)!
let expected = Data("RGNode Manager update v1\nv12.3.4\nRGNode-Manager-macOS-arm64.zip\n\(digest)\n".utf8)
precondition(publicKey.isValidSignature(signature, for: expected))
precondition(!publicKey.isValidSignature(signature, for: expected.dropLast()))
for invalid in [["setup", "different"], ["sign", "different", tag, digest],
                ["sign", pin, "v1.02.3", digest], ["sign", pin, tag, digest.uppercased()]] {
    do {
        _ = try UpdateSigner.run(invalid, read: { key }, insert: refuseInsert)
        fatalError("Accepted invalid request")
    } catch UpdateSigner.Failure.invalidRequest {} catch UpdateSigner.Failure.keyMismatch {}
}
for missing in [["setup", pin], sign] {
    do {
        _ = try UpdateSigner.run(missing, read: { nil }, insert: refuseInsert)
        fatalError("Accepted missing key")
    } catch UpdateSigner.Failure.missingKey {}
}
''')
        binary = self.root / "tests"
        source = Path(__file__).resolve().with_name("UpdateSigner.swift")
        subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-D", "UPDATE_SIGNER_TESTS",
                        str(source), str(main), "-o", str(binary)], cwd=self.root, env=self.env, check=True)
        subprocess.run([str(binary)], cwd=self.root, env=self.env, check=True)


if __name__ == "__main__":
    unittest.main()
