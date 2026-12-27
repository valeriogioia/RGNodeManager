"""Assemble the offline notices and check them against the frozen runtime."""

import argparse
from hashlib import sha256
from importlib.metadata import distribution
import json
from pathlib import Path
import sys
import sysconfig

from PyInstaller.archive.readers import CArchiveReader

TOOLS = Path(__file__).resolve().parent
REVIEW = TOOLS / "notices.sha256"
STATIC = {
    "Reticulum": "Reticulum.txt",
    "Reticulum components": "Reticulum-components.txt",
    "LXMF": "LXMF.txt",
    "pySerial": "pyserial.txt",
    "Python native libraries": "Python-native.txt",
    "Python acknowledgements": "Python-acknowledgements.txt",
    "OpenSSL": "OpenSSL.txt",
    "Rust components": "Rust-components.txt",
}
WHEELS = {"cryptography": "cryptography", "cffi": "cffi", "pycparser": "pycparser", "pyinstaller": "PyInstaller"}


def reviewed_versions():
    """Require the installed packages to match every pinned build input."""
    versions = {"Python": sys.version.split()[0]}
    for line in (TOOLS / "requirements.txt").read_text().splitlines():
        spec = line.partition("#")[0].strip()
        if not spec:
            continue
        name, _, version = spec.partition("==")
        if not version or distribution(name).version != version:
            raise ValueError(f"Expected an installed, pinned dependency matching {spec}")
        versions[name] = version
    return versions


def collect():
    """Read reviewed notices and collect all license files supplied by the wheels."""
    documents = {title: (TOOLS / "licenses" / name).read_text(encoding="utf-8")
                 for title, name in STATIC.items()}
    documents["Python"] = (Path(sysconfig.get_path("stdlib")) / "LICENSE.txt").read_text(encoding="utf-8")
    for name, title in WHEELS.items():
        package = distribution(name)
        paths = sorted(p for p in package.files if ".dist-info/licenses/" in str(p))
        if not paths:
            raise ValueError(f"Missing wheel licenses for {name}")
        sections = []
        for path in paths:
            text = package.locate_file(path).read_text(encoding="utf-8")
            if not text.strip():
                raise ValueError(f"Empty license for {name} in {path.name}")
            sections.append(f"{path.name}\n\n{text}" if len(paths) > 1 else text)
        documents[title] = "\n\n".join(sections)
    if any(not body.strip() for body in documents.values()):
        raise ValueError("An empty notice cannot be distributed")
    return documents


def review_record(documents, versions):
    """Fingerprint the reviewed dependency list and the exact offline texts."""
    inputs = {"versions": json.dumps(versions, sort_keys=True), **documents}
    return "".join(f"{sha256(text.encode()).hexdigest()}  {title}\n" for title, text in sorted(inputs.items()))


def check_runtime(radio, versions, documents):
    """Reject unreviewed imports, libraries and cryptography SBOM entries."""
    archive = CArchiveReader(str(radio / "Radio")).open_embedded_archive("PYZ.pyz")
    modules = set(archive.toc)
    roots = {mod.split(".")[0] for mod in modules}
    known = {"engine", "firmware", "firmware_bundle", "firmware_pacing", "protocol", "release_key", "telemetry",
             "neighbour_names", "neighbours", "RNS", "LXMF", "serial", "cryptography", "cffi", "pycparser"}
    unknown = roots - sys.stdlib_module_names - known
    vendors = {mod.split(".")[2] for mod in modules if mod.startswith("RNS.vendor.")}
    unknown.update(vendors - {"configobj", "i2plib", "platformutils", "umsgpack"})
    if unknown:
        raise ValueError(f"Review notices for frozen modules {sorted(unknown)}")

    internal = radio / "_internal"
    for path in internal.rglob("*"):
        if path.suffix == ".so":
            if path.stem.split(".")[0] not in sys.stdlib_module_names | {"_rust", "_cffi_backend"}:
                raise ValueError(f"Review the native extension {path.name}")
        if path.suffix == ".dylib" and path.name != "libpython3.12.dylib":
            raise ValueError(f"Review the native library {path.name}")

    sboms = internal / f"cryptography-{versions['cryptography']}.dist-info" / "sboms"
    for filename, title in (("cryptography-rust.cyclonedx.json", "Rust components"), ("sbom.json", "OpenSSL")):
        components = json.loads((sboms / filename).read_text(encoding="utf-8"))["components"]
        if not components:
            raise ValueError(f"Empty component list in {filename}")
        for item in components:
            name = item["name"]
            if name.startswith("cryptography-") and item["bom-ref"].startswith("path+file:"):
                continue  # Internal workspace crates use the cryptography license.
            label = f"{name} {item['version']}"
            if not any(line.casefold().split(" (")[0] == label.casefold()
                       for line in documents[title].splitlines()):
                raise ValueError(f"Missing {title} notice for {label}")


def package(resources, documents, verify):
    """Write all notices or compare a finished bundle with the reviewed originals."""
    directory = resources / "Licenses"
    if not verify:
        directory.mkdir(exist_ok=True)
    files = {directory / f"{title}.txt": text for title, text in documents.items()}
    combined = "\n\n".join(f"{name}\n{'=' * len(name)}\n\n{body.strip()}"
                           for name, body in sorted(documents.items()))
    files[resources / "THIRD_PARTY_NOTICES.txt"] = combined + "\n"
    if not verify:
        for path, text in files.items():
            path.write_text(text, encoding="utf-8")
    for name in ("NOTICE", "LICENSE"):
        files[resources / name] = (TOOLS.parent / name).read_text(encoding="utf-8")
    for path, text in files.items():
        if not path.is_file() or path.read_bytes() != text.encode():
            raise ValueError(f"Missing or changed notice in packaged app: {path.name}")
    print(f"Verified {len(documents)} component notices, consolidated notices, LICENSE and NOTICE")


def main():
    """Check the release inputs before signing or verify the extracted app."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("resources", type=Path)
    options = parser.add_mutually_exclusive_group()
    options.add_argument("--verify", action="store_true")
    options.add_argument("--print-hashes", action="store_true")
    args = parser.parse_args()
    versions = reviewed_versions()
    documents = collect()
    check_runtime(args.resources / "Radio", versions, documents)
    record = review_record(documents, versions)
    if args.print_hashes:
        print(record, end="")
        return
    if record != REVIEW.read_text(encoding="utf-8"):
        raise ValueError("Dependency versions or license texts changed. Review the notices as described in TECHNICAL.md.")
    package(args.resources, documents, args.verify)


if __name__ == "__main__":
    main()
