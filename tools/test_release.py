"""Exercise the release CLI in disposable Git repositories without network access."""

import hashlib
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


class ReleaseTests(unittest.TestCase):
    """Keep tag, commit, version and archive tests independent of the actual checkout."""

    def setUp(self):
        """Install the tool in an isolated project with synthetic release history."""
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.env = {name: value for name, value in os.environ.items() if not name.startswith("GIT_")}
        self.env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, GIT_TERMINAL_PROMPT="0")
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
        self.assertIn("RGNode-Manager-macOS-arm64.zip", commands)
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

    def test_package(self):
        """Require a passing verification and matching bundle before staging downloads."""
        build = self.root / "tools/build.sh"
        verify = self.root / "tools/verify.sh"
        build.write_text(
            "#!/bin/sh\nset -eu\nmkdir -p dist\n"
            "python3 - <<'PY'\n"
            "import zipfile\n"
            "with zipfile.ZipFile('dist/RGNode-Manager.zip', 'w') as archive:\n"
            "    archive.write('tools/Info.plist', 'RGNode Manager.app/Contents/Info.plist')\n"
            "PY\n"
        )
        verify.write_text("#!/bin/sh\nexit 1\n")
        for script in (build, verify):
            script.chmod(0o755)
        self.git("add", "tools")
        self.git("commit", "-m", "Simulated package")
        self.cli("prepare", "0.3.0")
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
        self.assertIn("existing package", self.cli("package", success=False))


if __name__ == "__main__":
    unittest.main()
