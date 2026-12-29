#!/usr/bin/env python3
"""Rebuild the three pinned Vision 01 offline ZIPs in a new local test directory."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import shutil
import tempfile
import zipfile
import zlib


RESOURCES = Path(__file__).resolve().parents[1] / "Spector" / "Resources"
ATLAS = RESOURCES / "SpectorAtlas"
VISION = RESOURCES / "SpectorVision"
ROUTING = RESOURCES / "SpectorRouting"
MIB = 1024 * 1024

# These are the published format's identity and byte counts, independent of
# the installed machine's ZIP writer. A different output is never re-pinned.
RELEASES = {
    "sa-national": ("a21ea1e44b3af0cc926cd849884a684db7e1edae559e16bf1af48ab0665c04b9",
                    7_920_559, 9_798_578),
    "sa-riyadh-ruh": ("6aa7c0f69debfec3a62893a3fec090312e289e2d9d3cb0dff92b3038837d91fc",
                      85_189_249, 109_412_297),
    "uz-tashkent": ("8ce05466b99174593007e9ea476337ecc9c61bc0f190e329696311e5526c0823",
                    70_233_884, 108_785_355),
}


def verified(path, expected):
    if not path.is_file() or path.is_symlink() or path.resolve() != path:
        raise ValueError(f"Missing or linked resource: {path}")
    digest = sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(MIB), b""):
            digest.update(block)
    if digest.hexdigest() != expected:
        raise ValueError(f"Resource checksum mismatch: {path}")
    return path


def checksums(folder, expected):
    lines = verified(folder / "SHA256SUMS", expected).read_text(encoding="utf-8").splitlines()
    return {line[66:]: line[:64] for line in lines}


def members(region, atlas, routing, styles):
    key = region["id"]
    single = json.dumps({"schema": 1, "regions": [region]}, sort_keys=True, ensure_ascii=False,
                        separators=(",", ":")).encode("utf-8") + b"\n"
    files = {"SpectorAtlas/atlas.json": single}
    for path, digest in atlas.items():
        if (path.startswith(("NOTO-", key + "/glyphs/", key + "/sprite"))
                or path == key + "/map.mbtiles"):
            files["SpectorAtlas/" + path] = verified(ATLAS / path, digest)
    for path, digest in styles.items():
        if path.startswith("styles/" + key + "/"):
            files["SpectorAtlas/" + path.removeprefix("styles/")] = verified(VISION / path, digest)
    if key != "sa-national":
        filename = key + ".sgr"
        files["SpectorRouting/" + filename] = verified(ROUTING / filename, routing[filename])
    return files


def build_one(root, key, files):
    pin, size, total = RELEASES[key]
    target = root / "releases" / pin / "offline.zip"
    target.parent.mkdir(parents=True)
    with zipfile.ZipFile(target, "x", compression=zipfile.ZIP_DEFLATED) as archive:
        for name, value in sorted(files.items()):
            info = zipfile.ZipInfo(name, (1980, 1, 1, 0, 0, 0))
            info.create_system = 3
            info.external_attr = 0o600 << 16
            info.compress_type = zipfile.ZIP_DEFLATED
            with archive.open(info, "w") as out:
                if isinstance(value, bytes):
                    out.write(value)
                else:
                    with value.open("rb") as stream:
                        shutil.copyfileobj(stream, out, MIB)
        if sum(item.file_size for item in archive.infolist()) != total:
            raise ValueError(f"{key}: wrong expanded size")
    try:
        verified(target, pin)
    except ValueError as exc:
        raise ValueError(f"{key}: ZIP differs from the Vision 01 fixture "
                         f"(zlib {zlib.ZLIB_RUNTIME_VERSION}). Use the original release for this test.") from exc
    if target.stat().st_size != size:
        raise ValueError(f"{key}: wrong ZIP size")


def build(output):
    if output.exists() or output.is_symlink():
        raise ValueError("Use a new output path")
    output = output.resolve()
    atlas = checksums(ATLAS, "34c8051d3a3279805fa6e7c64d3d3e85867bf34b1de3520c175a2e5b41b0df89")
    routing = checksums(ROUTING, "9bbbb107b580e04a87481279afcf8cc8886c9594133d4b9362d5339a1d068938")
    display = verified(VISION / "display.json",
                       "5de95b9fe4afb5877399df51d4501cadd16860676e3d4deaee997b77b25fcaab")
    styles = json.loads(display.read_bytes())["files"]
    catalog = json.loads(verified(ATLAS / "atlas.json", atlas["atlas.json"]).read_bytes())
    rows = {r["id"]: r for r in catalog["regions"]}
    if catalog["schema"] != 1 or set(rows) != set(RELEASES):
        raise ValueError("Unexpected region catalog")
    output.parent.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=output.parent, prefix=".spector-offline-") as tmp:
        stage = Path(tmp) / "site"
        for key in RELEASES:
            build_one(stage, key, members(rows[key], atlas, routing, styles))
        if output.exists() or output.is_symlink():
            raise ValueError("Output path is already in use")
        stage.rename(output)
    for key, (pin, size, total) in RELEASES.items():
        print(f"{key} {size} ZIP bytes, {total} expanded bytes, sha256={pin}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="Nonexistent destination for releases/<sha256>/offline.zip")
    try:
        build(parser.parse_args().output.expanduser())
    except (OSError, ValueError, KeyError, zipfile.BadZipFile, zlib.error) as error:
        parser.error(str(error))
