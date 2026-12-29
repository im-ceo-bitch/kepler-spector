#!/usr/bin/env python3
"""Check, or explicitly rebuild, the signed-in-app Drive resource archive."""
import argparse
import hashlib
from pathlib import Path
import re
import shutil
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "Spector/Resources/SpectorDrive"
PACKED = ROOT / "Spector/Resources/DrivePacked"
CODE = ROOT / "Spector/Core/DrivePackedAssets.swift"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(65536), b""):
            h.update(block)
    return h.hexdigest()


def inputs():
    records = {}
    for line in (SOURCE / "SHA256SUMS").read_text().splitlines():
        match = re.fullmatch(r"([0-9a-f]{64})  ([a-z]+\.[a-z]+)", line)
        require(match and match[2] not in records, "Malformed Drive manifest")
        pin, name = match.groups()
        path = SOURCE / name
        require(not path.is_symlink() and digest(path) == pin, f"Bad input {name}")
        records[name] = path
    require(len(records) == 17, "Expected 17 original assets")
    return records


def build(records, folder):
    shutil.copyfile(SOURCE / "SHA256SUMS", folder / "SHA256SUMS")
    with zipfile.ZipFile(folder / "drive.sdz", "x", allowZip64=False) as archive:
        for name, path in sorted(records.items()):
            row = zipfile.ZipInfo(name)
            row.create_system = 3
            row.external_attr = 0o100600 << 16
            archive.writestr(row, path.read_bytes(), compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)


def check(records, folder, pins):
    archive = folder / "drive.sdz"
    manifest = folder / "SHA256SUMS"
    require(not folder.is_symlink() and all(p.is_file() and not p.is_symlink() for p in folder.iterdir()),
            "Regular files only")
    require(set(folder.iterdir()) == {archive, manifest}, "Unexpected DrivePacked contents")
    require(manifest.read_bytes() == (SOURCE / "SHA256SUMS").read_bytes(), "Drive manifest mismatch")
    with zipfile.ZipFile(archive) as bundle:
        require(bundle.namelist() == sorted(records), "Drive membership mismatch")
        for key, path in records.items():
            entry = bundle.getinfo(key)
            require(entry.file_size == path.stat().st_size and entry.compress_type == zipfile.ZIP_DEFLATED
                    and not entry.extra and bundle.read(entry) == path.read_bytes(), f"Drive mismatch {key}")
    fields = {"archiveBytes": str(archive.stat().st_size), "archiveSHA256": '"' + digest(archive) + '"',
              "manifestSHA256": '"' + digest(manifest) + '"'}
    for key, value in fields.items():
        print(key, "=", value)
        if pins:
            require(f"{key} = {value}\n" in CODE.read_text(), f"Check {key} in DrivePackedAssets.swift")
    old = sum(p.stat().st_size for p in records.values()) + manifest.stat().st_size
    new = archive.stat().st_size + manifest.stat().st_size
    print(f"Drive: {old} original bytes, {new} bundled, {old-new} saved. All 17 files match.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write", action="store_true", help="Regenerate the archive and print pins for review")
    args = parser.parse_args()
    records = inputs()
    if args.write:
        PACKED.mkdir(exist_ok=True)
        require(not PACKED.is_symlink(), "Refusing a linked output")
        with tempfile.TemporaryDirectory(dir=PACKED.parent) as work:
            temp = Path(work)
            build(records, temp)
            check(records, temp, pins=False)
            for name in ["drive.sdz", "SHA256SUMS"]:
                (temp / name).replace(PACKED / name)
    else:
        check(records, PACKED, pins=True)


if __name__ == "__main__":
    main()
