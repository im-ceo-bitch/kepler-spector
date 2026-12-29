#!/usr/bin/env python3
"""Create a separate Debug-only Xcode project for a pinned Spector Maps HTTPS stand.

--pin is the SHA-256 of the staged online.json, not catalog.json or display.json.
No network calls. Nothing is written to the source project.
"""
import argparse
from contextlib import closing
import hashlib
import itertools
import json
from pathlib import Path
import re
import runpy
import shutil
import sqlite3
import tempfile
from urllib.parse import urlsplit
from pack_drive11 import check as check_drive, inputs as drive_inputs

ROOT = Path(__file__).resolve().parents[1]
RESOURCES = Path("Spector/Resources")
ATLAS = ROOT / RESOURCES / "SpectorAtlas"
DRIVE = ROOT / RESOURCES / "SpectorDrive"
GUARD = '#if !DEBUG\n#error("This Spector Maps test project may only be built in Debug.")\n#endif\n\n'


def require(condition, message):
    if not condition:
        raise ValueError(message)


def origin(value, game=False):
    # Only the simple HTTPS paths allowed by VisionStand or DriveAssets.
    host = r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?"
    segment = r"[A-Za-z0-9._~-]+" if game else r"[A-Za-z0-9_-]+"
    require(re.fullmatch(rf"https://{host}(?:\.{host})*(?::[0-9]+)?(?:/{segment})*/?", value),
            "Use a dedicated HTTPS URL without credentials, query parameters or fragments.")
    parts = urlsplit(value)
    require(parts.port != 0 and not {"..", "."}.intersection(parts.path.split("/")), "Invalid HTTPS prefix")
    return value.rstrip("/") + ("" if game else "/")


def digest(path):
    with path.open("rb") as stream:
        sha = hashlib.sha256()
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            sha.update(block)
    return sha.hexdigest()


def check_pack(folder):
    for line in (folder / "SHA256SUMS").read_text().splitlines():
        expected, name = line.split("  ", 1)
        require(Path(name).name == name and digest(folder / name) == expected, f"Invalid resource {name}")


def make_index(source, dest, expected):
    """Preserve cards.rid and metadata.rowid, including gaps. Never copy tile payloads."""
    require(digest(source) == expected, f"Unexpected map release {source}")
    dest.parent.mkdir()
    tables = {"metadata": ("rowid, *", "rowid"), "cards": ("*", "rid"),
              "terms": ("*", "term, card"), "doors": ("*", "site_id, id")}
    with closing(sqlite3.connect(dest.as_uri(), uri=True)) as db:
        db.execute("ATTACH DATABASE ? AS src", (source.as_uri() + "?mode=ro&immutable=1",))
        schema = db.execute("SELECT type, name, sql FROM src.sqlite_master WHERE sql IS NOT NULL "
                            "AND tbl_name <> 'tiles' ORDER BY rowid").fetchall()
        require({name for kind, name, _ in schema if kind == "table"} == set(tables), "Unexpected map schema")
        for field in ("page_size", "user_version", "application_id"):
            value = db.execute(f"PRAGMA src.{field}").fetchone()[0]
            db.execute(f"PRAGMA main.{field}={value}")
        db.execute("PRAGMA foreign_keys=ON")
        with db:
            for kind, name, sql in schema:
                require(kind in {"table", "index"}, f"Unexpected object {name}")
                db.execute(sql)
            # rid is the INTEGER PRIMARY KEY alias for cards.rowid.
            db.execute("INSERT INTO main.metadata(rowid, name, value) SELECT rowid, name, value FROM src.metadata")
            for table in ("cards", "terms", "doors"):
                db.execute(f"INSERT INTO main.{table} SELECT * FROM src.{table}")
        require(db.execute("PRAGMA main.integrity_check").fetchall() == [("ok",)], "Index integrity failure")
        require(db.execute("PRAGMA main.foreign_key_check").fetchone() is None, "Orphan search term")
        require(not db.execute("SELECT 1 FROM main.sqlite_master WHERE tbl_name='tiles'").fetchone(),
                "Unexpected local tile data")
        counts = {}
        for table, (fields, order) in tables.items():
            query = f"SELECT {fields} FROM {{}}.{table} ORDER BY {order}"
            original = db.execute(query.format("src"))
            written = db.execute(query.format("main"))
            count = 0
            for left, right in itertools.zip_longest(original, written):
                require(left == right, f"Data mismatch in {table}")
                count += 1
            counts[table] = count
    print(dest.parent.name, counts, dest.stat().st_size, "bytes")


def copy_project(out, base, pin, game):
    def ignore(directory, names):
        folder = Path(directory)
        skip = {name for name in names if name.startswith(".") or name in
                {"xcuserdata", "DerivedData", "build", "SourcePackages", "__pycache__"}}
        if folder == ROOT / RESOURCES:
            skip.update({"SpectorAtlas", "SpectorDrive"})
            if game:
                skip.add("DrivePacked")
        for name in set(names) - skip:
            require(not (folder / name).is_symlink(), f"Unexpected symbolic link {folder / name}")
        return skip

    for name in ("Spector.xcodeproj", "Shared", "Spector", "SpectorRideWidget", "SpectorTests", "SpectorUITests"):
        require(not (ROOT / name).is_symlink(), f"Unexpected symbolic link {name}")
        shutil.copytree(ROOT / name, out / name, ignore=ignore)
    (out / "scripts").mkdir()
    for name in ("stage_maps11.py", "road_pack11.py", "generate_project.py"):
        script = ROOT / "scripts" / name
        require(script.is_file() and not script.is_symlink(), f"Missing build tool {name}")
        shutil.copy2(script, out / "scripts" / name)
    project = (out / "Spector.xcodeproj/project.pbxproj").read_text()
    require("Spector/Resources/SpectorVision" in project and "Spector/Core/VisionDelivery.swift" in project,
            "Xcode project lacks the SpectorVision folder or VisionDelivery.swift.")
    require("Spector/Resources/DrivePacked" in project and "Spector/Resources/SpectorDrive" not in project
            and "scripts/stage_maps11.py" in project and "scripts/road_pack11.py" in project,
            "Regenerate the Xcode project to include packed resources and map staging.")
    app = out / "Spector/App/SpectorApp.swift"
    app.write_text(GUARD + app.read_text())
    resources = out / RESOURCES
    vision = resources / "SpectorVision"
    display = json.loads((vision / "display.json").read_text())
    require(digest(ATLAS / "atlas.json") == display["base_atlas_sha256"], "Unexpected base atlas")
    for name, expected in display["files"].items():
        require((vision / name).resolve().is_relative_to(vision) and digest(vision / name) == expected,
                f"Unexpected style {name}")
    with (vision / "stand.json").open("x") as settings:
        json.dump({"base": base, "sha256": pin}, settings, indent=2)
    atlas = resources / "SpectorAtlas"
    atlas.mkdir()
    shutil.copyfile(ATLAS / "atlas.json", atlas / "atlas.json")
    # Pin the original files for offline installation. The compact local
    # search indexes below deliberately have different hashes from MBTiles.
    shutil.copyfile(ATLAS / "SHA256SUMS", atlas / "offline.sha256")
    for notice in ("NOTO-CORE-LICENSE.txt", "NOTO-CJK-LICENSE.txt"):
        shutil.copyfile(ATLAS / notice, atlas / notice)
    regions = json.loads((atlas / "atlas.json").read_text())["regions"]
    require({r["id"] for r in regions} == {"sa-national", "sa-riyadh-ruh", "uz-tashkent"}, "Invalid regions")
    for region in regions:
        file = Path(region["id"]) / "map.mbtiles"
        make_index(ATLAS / file, atlas / file, region["mbtiles_sha256"])
    check_pack(resources / "SpectorRouting")
    drive = resources / "DrivePacked"
    if game:
        drive_inputs()
        drive.mkdir()
        shutil.copyfile(DRIVE / "SHA256SUMS", drive / "SHA256SUMS")
        (drive / "origin.txt").write_text(game)
    else:
        check_drive(drive_inputs(), drive, pins=True)
    runpy.run_path(str(out / "scripts/generate_project.py"), run_name="__main__")
    size = sum(p.stat().st_size for p in resources.rglob("*") if p.is_file())
    print("Debug resource files:", size, "bytes before compilation, signing and App Store processing")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--origin", required=True, help="HTTPS directory containing online.json")
    parser.add_argument("--pin", required=True, help="64 hexadecimal digits for online.json")
    parser.add_argument("--game-origin", help="HTTPS directory containing the 17 Spector Drive files")
    parser.add_argument("--out", required=True, type=Path, help="New or empty directory outside the repository")
    args = parser.parse_args()
    try:
        base = origin(args.origin)
        game = origin(args.game_origin, game=True) if args.game_origin is not None else None
        require(re.fullmatch("[0-9a-fA-F]{64}", args.pin), "Invalid --pin")
        dest = args.out.expanduser()
        require(not dest.is_symlink(), "Output cannot be a symbolic link")
        dest = dest.resolve()
        require(not dest.is_relative_to(ROOT) and not ROOT.is_relative_to(dest), "Choose an external directory")
        require(not dest.exists() or (dest.is_dir() and not any(dest.iterdir())), "Output must be empty")
        dest.parent.mkdir(exist_ok=True, parents=True)
        with tempfile.TemporaryDirectory(dir=dest.parent, prefix=".spector-test-") as temp:
            staged = Path(temp) / "stand"
            copy_project(staged, base, args.pin.lower(), game)
            staged.rename(dest)
        print("Debug only:", dest / "Spector.xcodeproj")
    except (OSError, ValueError, KeyError, sqlite3.Error) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
