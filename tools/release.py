#!/usr/bin/env python3
"""Manage local RGNode Manager release candidates. See docs/releasing.md."""

import argparse
import datetime
import difflib
import hashlib
import plistlib
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PLIST = "tools/Info.plist"
LOG = "CHANGELOG.md"
VERSION = "CFBundleShortVersionString"
BUILD = "CFBundleVersion"
BUNDLE = "RGNode Manager.app/Contents/Info.plist"
ASSET = "RGNode-Manager-macOS-arm64.zip"


def git(*args):
    """Run Git from the project root and surface failures without continuing."""
    result = subprocess.run(["git", *args], cwd=ROOT, capture_output=True, text=True)
    if result.returncode:
        raise ValueError(result.stderr.strip() or f"git {args[0]} failed")
    return result.stdout.rstrip("\n")


def version_parts(version):
    """Reject ambiguous versions and compare the three components numerically."""
    if not re.fullmatch(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", version):
        raise ValueError("Use three decimal numbers such as 0.3.0.")
    return tuple(map(int, version.split(".")))


def metadata(xml):
    """Read the exact app version and build number used by tools/build.sh."""
    fields = plistlib.loads(xml)
    version = fields.get(VERSION)
    build = fields.get(BUILD)
    if not isinstance(version, str) or not isinstance(build, str) or not re.fullmatch("[1-9][0-9]*", build):
        raise ValueError("Invalid app version or build number in Info.plist.")
    version_parts(version)
    return version, int(build)


def update_plist(text, version, build):
    """Edit only the two string values and validate the resulting property list."""
    for key, value in ((VERSION, version), (BUILD, str(build))):
        pattern = rf"(<key>{key}</key>\s*<string>)[^<]*(</string>)"
        text, count = re.subn(pattern, rf"\g<1>{value}\g<2>", text)
        if count != 1:
            raise ValueError(f"Expected exactly one {key} in {PLIST}.")
    if metadata(text.encode()) != (version, build):
        raise ValueError("Unable to apply version changes.")
    return text


def sections(text):
    """Index the changelog by unique section name, preserving older undated releases."""
    parts = re.split(r"^## (.+)$", text, flags=re.MULTILINE)
    entries = {}
    for heading, body in zip(parts[1::2], parts[2::2]):
        key = heading.partition(" - ")[0]
        if key in entries:
            raise ValueError(f"Duplicate changelog heading for {key}.")
        entries[key] = (heading, body.strip("\n"))
    return parts[0], entries


def pending(entries):
    """Require the pending section before moving or finalizing any notes."""
    if next(iter(entries), None) != "Unreleased":
        raise ValueError("Start the changelog with ## Unreleased.")
    return entries["Unreleased"][1]


def notes(entries, version):
    """Retrieve just the release body, never any following version's notes."""
    if version not in entries:
        raise ValueError(f"Missing changelog section for {version}. Run prepare first.")
    return entries[version][1]


def clean():
    """Exclude any extra source files or edits from a release commit and build."""
    if git("status", "--porcelain", "--untracked-files=normal"):
        raise ValueError("Commit or set aside working tree changes and untracked files first.")


def untagged(version):
    """Refuse to replace an existing release or prepare a revision of it."""
    if git("tag", "--list", f"v{version}"):
        raise ValueError(f"Tag v{version} already exists. Choose a new version.")


def status():
    """Summarize the nearest reachable release and the pending changelog."""
    version, build = metadata((ROOT / PLIST).read_bytes())
    _, entries = sections((ROOT / LOG).read_text(encoding="utf-8"))
    body = pending(entries)
    print(f"RGNode Manager {version} (build {build})")
    if git("tag", "--merged", "HEAD", "--list", "v[0-9]*"):
        tag = git("describe", "--tags", "--abbrev=0", "--match", "v[0-9]*")
        count = git("rev-list", "--count", f"refs/tags/{tag}..HEAD")
        print(f"Last release {tag} ({count} commits since)")
    else:
        print("No release tags on this branch.")
    print("Unreleased")
    print(body.strip() or "No pending changes.")


def candidate(args):
    """Prepare a new version or fold late fixes into a subsequent build."""
    branch = git("rev-parse", "--abbrev-ref", "HEAD")
    if not args.any_branch and not re.fullmatch("main|release/.+", branch):
        raise ValueError("Use main or release/*, or pass --any-branch.")
    if not args.dry_run:
        clean()
    original = {name: (ROOT / name).read_text(encoding="utf-8") for name in (PLIST, LOG)}
    current, build = metadata(original[PLIST].encode())
    before, entries = sections(original[LOG])
    changes = pending(entries)
    version = args.version if args.command == "prepare" else current
    if version_parts(version) < version_parts(current):
        raise ValueError(f"Cannot go below {current}.")
    untagged(version)
    if args.command == "prepare":
        if version in entries:
            raise ValueError(f"{version} already has notes. Use build for a new candidate.")
        if not changes.strip() and not args.allow_empty:
            raise ValueError("Nothing under Unreleased. Use --allow-empty to proceed.")
        date = datetime.date.fromisoformat(args.date)
        if date.isoformat() != args.date:
            raise ValueError("Use YYYY-MM-DD for the release date.")
        heading = f"{version} - {date}"
    else:
        existing = notes(entries, version)
        heading = entries.pop(version)[0]
        changes = "\n\n".join(filter(None, (changes, existing)))
    del entries["Unreleased"]
    updated = [("Unreleased", ""), (heading, changes), *entries.values()]
    log = before + "".join(f"## {title}\n\n" + (body + "\n\n" if body else "") for title, body in updated)
    build += 1
    revised = {PLIST: update_plist(original[PLIST], version, build), LOG: log.rstrip("\n") + "\n"}
    for name, text in revised.items():
        if text == original[name]:
            continue
        if args.dry_run:
            sys.stdout.writelines(difflib.unified_diff(
                original[name].splitlines(True), text.splitlines(True), f"a/{name}", f"b/{name}"
            ))
        else:
            (ROOT / name).write_text(text, encoding="utf-8")
    if args.dry_run:
        return
    if not args.no_commit:
        message = f"chore (release {version}): Prepare build {build}"
        git("commit", "-m", message, "--", PLIST, LOG)
    print(f"Prepared {version} (build {build}).")


def commit_id(ref):
    """Resolve a local reference once so that subsequent reads agree."""
    return git("rev-parse", "--verify", "--end-of-options", f"{ref}^{{commit}}")


def release_at(commit, allow_unreleased=False):
    """Read and validate a candidate directly from the selected commit."""
    version, build = metadata(git("show", f"{commit}:{PLIST}").encode())
    _, entries = sections(git("show", f"{commit}:{LOG}"))
    notes(entries, version)
    if pending(entries).strip() and not allow_unreleased:
        raise ValueError("Unreleased entries remain. Run build or select the tested commit.")
    return version, build


def destination(version, build, commit):
    """Keep the ZIP and checksum together for one precise build."""
    return Path("dist/releases") / f"v{version}" / f"build-{build}-{commit[:12]}"


def package():
    """Build and verify a clean checkout before exporting a versioned Apple Silicon ZIP."""
    clean()
    commit = commit_id("HEAD")
    version, build = release_at(commit)
    output = ROOT / destination(version, build, commit)
    if output.exists():
        raise ValueError(f"Keep the existing package in {output.relative_to(ROOT)} or move it first.")
    for tool in ("tools/build.sh", "tools/verify.sh"):
        subprocess.run([str(ROOT / tool)], cwd=ROOT, check=True)
    clean()
    if commit_id("HEAD") != commit:
        raise ValueError("The checked-out commit changed during packaging.")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as stage:
        archive = Path(stage) / ASSET
        shutil.copyfile(ROOT / "dist/RGNode-Manager.zip", archive)
        with zipfile.ZipFile(archive) as zipped:
            if metadata(zipped.read(BUNDLE)) != (version, build):
                raise ValueError("The ZIP version or build differs from the checked-out commit.")
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        (Path(stage) / "SHA256SUMS.txt").write_text(f"{digest}  {archive.name}\n", encoding="ascii")
        Path(stage).rename(output)
    print(f"Verified package in {output.relative_to(ROOT)}")


def tag(args):
    """Tag only the selected source and print manual publication directions."""
    if args.commit == "HEAD":
        clean()
    commit = commit_id(args.commit)
    version, build = release_at(commit, args.allow_unreleased)
    untagged(version)
    name = f"v{version}"
    git("tag", "-a", name, "-m", f"RGNode Manager {version} (build {build})", commit)
    print(f"Created local tag {name} at {commit[:12]}. Check the package before publishing.")
    branch = git("rev-parse", "--abbrev-ref", "HEAD")
    if branch != "HEAD" and branch in git("branch", "--contains", commit, "--format=%(refname:short)").splitlines():
        print(f"git push --atomic origin {shlex.quote('refs/heads/' + branch)} refs/tags/{name}")
    else:
        print(f"git push origin refs/tags/{name}")
    directory = destination(version, build, commit)
    print(f"tools/release.py notes --commit {name} > {directory}/NOTES.md")
    print(f"gh release create {name} {directory}/{ASSET} "
          f"{directory}/SHA256SUMS.txt --verify-tag --latest "
          f"--title 'RGNode Manager {version} · Apple Silicon' --notes-file {directory}/NOTES.md")


def main():
    """Parse local release operations without pushing, signing in or uploading."""
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("status", help="show current version, last tag and pending changes")
    prepare = commands.add_parser("prepare", help="start a new version")
    prepare.add_argument("version")
    prepare.add_argument("--date", default=datetime.date.today().isoformat(), metavar="YYYY-MM-DD")
    prepare.add_argument("--allow-empty", action="store_true", help="allow empty release notes")
    build = commands.add_parser("build", help="advance the build number and collect late fixes")
    for action in (prepare, build):
        action.add_argument("--dry-run", action="store_true", help="print the diff without making changes")
        action.add_argument("--no-commit", action="store_true", help="leave changes in the working tree")
        action.add_argument("--any-branch", action="store_true", help="override main or release/* restriction")
    commands.add_parser("package", help="build, test and export the ZIP and SHA-256 checksum")
    mark = commands.add_parser("tag", help="create a local annotated tag and print publication commands")
    mark.add_argument("--commit", default="HEAD")
    mark.add_argument("--allow-unreleased", action="store_true", help="allow pending changelog entries")
    show = commands.add_parser("notes", help="print the requested release notes")
    show.add_argument("version", nargs="?")
    show.add_argument("--commit", help="read from a commit or tag instead of the working tree")
    args = parser.parse_args()
    if args.command == "status":
        status()
    elif args.command in ("prepare", "build"):
        candidate(args)
    elif args.command == "package":
        package()
    elif args.command == "tag":
        tag(args)
    elif args.command == "notes":
        if args.commit:
            commit = commit_id(args.commit)
            current, _ = metadata(git("show", f"{commit}:{PLIST}").encode())
            text = git("show", f"{commit}:{LOG}")
        else:
            current, _ = metadata((ROOT / PLIST).read_bytes())
            text = (ROOT / LOG).read_text(encoding="utf-8")
        print(notes(sections(text)[1], args.version or current))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, OSError, subprocess.CalledProcessError, plistlib.InvalidFileException,
            zipfile.BadZipFile) as error:
        sys.exit(f"Release stopped. {error}")
