#!/usr/bin/env python3
"""Check release inputs and the contents of the macOS disk image."""
import hashlib
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile

from release_policy import PRIVATE_DIRS, check_content, check_path, require

ROOT = Path(__file__).resolve().parents[1]

def check_file(path, label):
    check_path(path if isinstance(label, Path) else Path(label))
    if path.is_symlink():
        require(not os.path.isabs(os.readlink(path)), f"Absolute symlink: {label}")
    elif path.is_file():
        check_content(path.read_bytes(), label)


def check_sources():
    names = subprocess.check_output(["git", "ls-files", "-z"], cwd=ROOT).split(b"\0")
    for name in (os.fsdecode(value) for value in names if value):
        relative = Path(name)
        require(not PRIVATE_DIRS.intersection(relative.parts), f"Generated directory tracked: {name}")
        require(relative.suffix not in {".app", ".dmg", ".pyc"}, f"Build artifact tracked: {name}")
        check_file(ROOT / relative, name)


def check_dmg(dmg, version):
    checksum = dmg.with_suffix(".dmg.sha256")
    with dmg.open("rb") as handle:
        # Stream the image because shipping it may eventually exceed available memory.
        digest = hashlib.sha256()
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    require(checksum.read_text().split()[0] == digest.hexdigest(), "DMG SHA-256 mismatch")
    with tempfile.TemporaryDirectory(prefix="trafficlab-release-check-") as temporary:
        volume = Path(temporary).resolve()
        subprocess.run(["hdiutil", "attach", str(dmg), "-readonly", "-nobrowse",
                        "-mountpoint", str(volume), "-quiet"], check=True)
        try:
            app = volume / "TrafficLab.app"
            allowed = {"TrafficLab.app", "Applications", ".VolumeIcon.icns", ".fseventsd", ".Trashes", ".Spotlight-V100"}
            unexpected = {path.name for path in volume.iterdir()} - allowed
            require(not unexpected, f"Unexpected files in DMG: {sorted(unexpected)}")
            require(os.readlink(volume / "Applications") == "/Applications", "Missing Applications shortcut")
            require((volume / ".VolumeIcon.icns").is_file(), "Missing DMG icon")
            config = plistlib.loads((app / "Contents/Info.plist").read_bytes())
            require(config["CFBundleShortVersionString"] == version, "App version differs from release version")
            subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
            for path in app.rglob("*"):
                relative = path.relative_to(app)
                require(not PRIVATE_DIRS.intersection(relative.parts), f"Unexpected directory: {relative}")
                require(not {"test", "tests", "testdata", "fixtures"}.intersection(part.lower() for part in relative.parts)
                        and not path.match("test_*.py") and not path.match("*_test.py")
                        and path.suffix.lower() != ".xctest",
                        f"Test file or directory in installer: {relative}")
                check_file(path, relative)
        finally:
            subprocess.run(["hdiutil", "detach", str(volume), "-quiet"], check=True)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("Usage: python3 scripts/verify-release.py <DMG file> <version>")
    check_sources()
    check_dmg(Path(sys.argv[1]).resolve(strict=True), sys.argv[2])
    print("Tracked sources, DMG contents, signature, version, and SHA-256 passed.")
