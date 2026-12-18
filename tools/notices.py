"""Collect notices from the exact Python installation used for the app."""

from importlib.metadata import distribution
from pathlib import Path
import shutil
import sys
import sysconfig


def install(target):
    """Include the interpreter and packaged libraries' own notices."""
    target.mkdir(parents=True, exist_ok=True)
    for name in ("cryptography", "cffi", "pycparser", "pyinstaller"):
        package = distribution(name)
        paths = [item for item in package.files if ".dist-info/licenses/" in str(item)]
        if not paths:
            raise RuntimeError(f"No notices for {name}")
        for item in paths:
            shutil.copyfile(package.locate_file(item), target / f"{name}-{item.name}")
    license_file = Path(sysconfig.get_path("stdlib")) / "LICENSE.txt"
    shutil.copyfile(license_file, target / "Python.txt")


if __name__ == "__main__":
    install(Path(sys.argv[1]))
