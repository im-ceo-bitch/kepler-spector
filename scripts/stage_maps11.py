#!/usr/bin/env python3
"""Xcode-only staging. Source maps, signed pins and downloaded offline packs never change."""
import argparse
import hashlib
import os
from pathlib import Path
import shutil
import sys
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
MAP = "SpectorAtlas"
ROAD = "SpectorRouting"
UZ = "uz-tashkent/map.mbtiles"
REGIONS = ("sa-riyadh-ruh", "uz-tashkent")


def require(value, message):
    if not value:
        raise ValueError(message)


def digest(path):
    with path.open("rb") as stream:
        return hash_stream(stream)


def hash_stream(stream):
    h = hashlib.sha256()
    for part in iter(lambda: stream.read(1024*1024), b""):
        h.update(part)
    return h.hexdigest()


def listing(folder):
    require(folder.is_dir() and not folder.is_symlink(), f"Missing or invalid resource path {folder}")
    paths = set()
    for item in folder.rglob("*"):
        require(not item.is_symlink(), f"Unexpected link {item}")
        if item.is_file() and item.name != ".DS_Store":
            paths.add(item.relative_to(folder).as_posix())
    return paths


def validated(folder):
    names = listing(folder)
    records = {}
    for line in (folder/"SHA256SUMS").read_text().splitlines():
        pin, name = line.split("  ", 1)
        require(name in names and name not in records and name != "SHA256SUMS", f"Unexpected input {name}")
        require(digest(folder/name) == pin, f"Changed asset {name}")
        records[name] = pin
    require(set(records) | {"SHA256SUMS"} == names, "Untracked map asset")
    return names


def verify(resources, app):
    import road_pack11
    original = validated(resources/MAP)
    actual = listing(app/MAP)
    require(actual == (original - {UZ}) | {"uz-tashkent/map.sdz"}, "Wrong packaged map membership")
    for name in original - {UZ}:
        require(digest(app/MAP/name) == digest(resources/MAP/name), f"Map asset changed {name}")
    with zipfile.ZipFile(app/MAP/"uz-tashkent/map.sdz") as z:
        require(z.namelist() == ["map.mbtiles"], "Unexpected packed map")
        with z.open("map.mbtiles") as source:
            require(hash_stream(source) == digest(resources/MAP/UZ), "Unpacked map differs")
    validated(resources/ROAD)
    graphs = listing(app/ROAD)
    require(graphs == {"SHA256SUMS", *(r+".sgrz" for r in REGIONS)}, "Wrong routing membership")
    require(digest(app/ROAD/"SHA256SUMS") == digest(resources/ROAD/"SHA256SUMS"), "SGR manifest changed")
    for r in REGIONS:
        require(road_pack11.verify(resources/ROAD/(r+".sgr"), app/ROAD/(r+".sgrz")) is not False,
                "Graph did not round trip")
    return {MAP: len(actual), ROAD: len(graphs)}


def stage(resources, app, debug=False):
    # Operate on our declared outputs only, never an arbitrary project/source folder.
    require(app.name.endswith(".app") and not app.is_symlink() and app.is_dir(), "Expected target .app")
    require(app.resolve() != resources.resolve() and resources.resolve() not in app.resolve().parents,
            "Refusing to stage into the source tree")
    preview = (resources/"SpectorVision/stand.json").exists()
    require(not preview or debug, "Online stand cannot be shipped")
    atlas = listing(resources/MAP) if preview else validated(resources/MAP)
    graphs = validated(resources/ROAD)
    require(graphs == {"SHA256SUMS", *(r+".sgr" for r in REGIONS)}, "Unexpected routing release")
    require(UZ in atlas, "Regional database missing")
    for group, names in [(MAP, atlas), (ROAD, graphs)]:
        dest = app/group
        require(not dest.is_symlink(), "Unexpected link at staging output")
        if dest.exists():
            require(dest.is_dir(), "Invalid output directory")
            for item in dest.iterdir():
                require(not item.is_symlink(), "Unexpected symbolic link")
                if item.is_dir():
                    shutil.rmtree(item)
                else:
                    item.unlink()
        else:
            dest.mkdir()
        for name in sorted(names):
            source = resources/group/name
            out = dest/name
            out.parent.mkdir(parents=True, exist_ok=True)
            if not preview and group == MAP and name == UZ:
                require(source.stat().st_size == 87_824_384, "Unrecognized Tashkent release")
                entry = zipfile.ZipInfo("map.mbtiles")
                entry.create_system = 3
                entry.external_attr = 0o100600 << 16
                with zipfile.ZipFile(out.with_suffix(".sdz"), "x", allowZip64=False) as z:
                    z.writestr(entry, source.read_bytes(), compress_type=zipfile.ZIP_DEFLATED, compresslevel=6)
            elif not preview and group == ROAD and name.endswith(".sgr"):
                import road_pack11
                road_pack11.pack(source, out.with_suffix(".sgrz"))
            else:
                shutil.copyfile(source, out)
        print(group, sum((dest/k).stat().st_size for k in listing(dest)), "bytes", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verify", action="store_true")
    args = parser.parse_args()
    resources = Path(os.environ["SRCROOT"])/"Spector/Resources"
    app = Path(os.environ["TARGET_BUILD_DIR"])/os.environ["UNLOCALIZED_RESOURCES_FOLDER_PATH"]
    if args.verify:
        print(verify(resources, app))
    else:
        stage(resources, app, os.environ["CONFIGURATION"] == "Debug")
