#!/usr/bin/env bash
# Optional first argument is a local Vision preview directory with catalog.json
# and releases/<sha>/offline.zip. Otherwise build one ZIP at a time from the app.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
ulimit -c 0
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
flags=(-swift-version 5 -O -j 1 -parse-as-library -lz -module-cache-path "$work/modules")
if [[ "$(uname -s)" == Linux ]]; then
    printf '#define OPENSSL_SUPPRESS_DEPRECATED\n#include <openssl/sha.h>\n#include <zlib.h>\n' > "$work/headers.h"
    flags+=(-use-ld=lld -import-objc-header "$work/headers.h" -lcrypto)
fi
"${SWIFTC:-swiftc}" "${flags[@]}" Spector/Core/AtlasPackArchive.swift scripts/PackArchiveChecks.swift -o "$work/check"
rm -rf -- "$work/modules"
python3 -B - "$work" "${1:-${VISION_SITE:-}}" <<'PY'
import hashlib, io, json, random, shutil, struct, subprocess, sys, warnings, zipfile
from pathlib import Path

work = Path(sys.argv[1]).resolve()
site = Path(sys.argv[2]) if sys.argv[2] else None
resources = Path("Spector/Resources")
atlas = resources / "SpectorAtlas"
regions = json.loads((atlas / "atlas.json").read_bytes())["regions"]
published = {row["id"]: row["offline"] for row in json.loads((site / "catalog.json").read_bytes())["regions"]} if site else {}

def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(65536), b""):
            h.update(block)
    return h.hexdigest()

def run(records):
    checks = work / "checks.json"
    checks.write_text(json.dumps(records))
    subprocess.run([str(work / "check"), str(checks)], check=True)

def build(target, pairs):
    with zipfile.ZipFile(target, "w") as output:
        for key, value in pairs:
            info = zipfile.ZipInfo(key)
            info.compress_type = zipfile.ZIP_DEFLATED
            info.create_system = 3
            info.external_attr = 0o600 << 16
            with output.open(info, "w") as dest:
                if isinstance(value, bytes):
                    dest.write(value)
                else:
                    with value.open("rb") as src:
                        shutil.copyfileobj(src, dest, 65536)

for row in regions:
    rid = row["id"]
    folder = atlas / rid
    single = json.dumps(dict(schema=1, regions=[row]), ensure_ascii=False,
                        sort_keys=True, separators=(",", ":")).encode() + b"\n"
    files = {"SpectorAtlas/atlas.json": single}
    for path in [*atlas.glob("NOTO-*-LICENSE.txt"), *folder.rglob("*")]:
        if path.is_file() and not path.name.startswith(("style-", "drive-")):
            files[path.relative_to(resources).as_posix()] = path
    for style in (resources / "SpectorVision/styles" / rid).glob("*.json"):
        files[f"SpectorAtlas/{rid}/{style.name}"] = style
    if rid != "sa-national":
        key = f"SpectorRouting/{rid}.sgr"
        files[key] = resources / key
    hashes = {k: hashlib.sha256(v).hexdigest() if isinstance(v, bytes) else digest(v) for k, v in files.items()}
    total = sum(len(v) if isinstance(v, bytes) else v.stat().st_size for v in files.values())
    if site:
        package = published[rid]
        path = (site / package["path"]).resolve()
        assert path.is_relative_to(site.resolve()) and package["installed_bytes"] == total
        assert package["bytes"] == path.stat().st_size and package["sha256"] == digest(path)
    else:
        path = work / "local.zip"
        build(path, sorted(files.items()))
    run([dict(name=rid, path=str(path), region=rid, bytes=path.stat().st_size,
              installed=total, sha256=digest(path), content=hashes)])
    if not site:
        path.unlink()

def pack(items):
    data = io.BytesIO()
    with warnings.catch_warnings():
        warnings.simplefilter("ignore", UserWarning)
        build(data, items)
    return data.getvalue()

prefix = "SpectorAtlas/sa-national/"
items = [("SpectorAtlas/atlas.json", b"small"),
         ("SpectorAtlas/NOTO-CJK-LICENSE.txt", b"one"),
         ("SpectorAtlas/NOTO-CORE-LICENSE.txt", b"two"),
         (prefix + "glyphs/Spector Sans Regular/0-255.pbf", b"font"),
         (prefix + "map.mbtiles", random.Random(9).randbytes(8192))]
items += [(prefix + f"style-{lang}{dark}.json", b"style") for lang in ("en", "ar") for dark in ("", "-dark")]
installed = sum(len(v) for k, v in items)
seed = pack(items)
central = seed.index(b"PK\x01\x02")
end = len(seed) - 22
tests = []

def add(name, data=seed, **overrides):
    p = work / f"case-{len(tests)}.zip"
    p.write_bytes(data)
    tests.append(dict(name=name, path=str(p), bytes=len(data), installed=installed, region="sa-national",
                      sha256=hashlib.sha256(data).hexdigest()) | overrides)

add("small ZIP", content={k: hashlib.sha256(v).hexdigest() for k, v in items})
add("wrong hash", sha256="a"*64)
add("short digest", sha256="0")
add("wrong region", region="sa-riyadh-ruh")
add("unknown region", region="..")
add("changed size", bytes=len(seed)+1)
add("archive cap", bytes=128*1024*1024+1)
add("installed cap", installed=160*1024*1024+1)
add("aggregate underflow", installed=installed+1)
add("aggregate overflow", installed=installed-1)
add("truncated", seed[:-1])
add("suffix", seed + b"tail")
add("prefix", b"prefix" + seed)
add("missing license", pack(items[1:]), installed=installed-len(items[0][1]))
add("missing map", pack(items[:4]+items[5:]), installed=installed-len(items[4][1]))
for name in ["../escape", "/tmp/absolute", "bad\\key", "SpectorAtlas/../escape", ".hidden", "a:b",
             "SpectorAtlas/atlas.json", "SpectorAtlas/ATLAS.JSON", prefix+"map.mbtiles/",
             prefix+"glyphs/Spector Sans Regular/1-255.pbf", "SpectorRouting/sa-national.sgr"]:
    add("invalid member "+name, pack(items+[(name, b"x")]), installed=installed+1)
bomb = b"x" * 1_000_000
add("ratio", pack([(items[0][0], bomb)]+items[1:]), installed=installed+len(bomb)-len(items[0][1]))

def change(name, edits):
    data = bytearray(seed)
    for offset, fmt, value in edits:
        struct.pack_into("<"+fmt, data, offset, value)
    add(name, bytes(data))

for offset, fmt, value, name in [
        (central+40, "H", 0o120777, "symlink"), (central+40, "H", 0o040700, "directory"),
        (central+40, "H", 0o060600, "device"), (central+42, "I", 4, "offset"),
        (central+30, "H", 2, "extra"), (end+8, "H", 1, "count"),
        (end+4, "H", 1, "multiple disks"), (end+16, "I", 0xffffffff, "zip64"),
        (30, "B", 0, "local name"), (central+46, "B", 0, "nul name"),
        (14, "I", 0, "conflicting checksums"), (30+len(items[0][0]), "B", 255, "bad stream")]:
    change(name, [(offset, fmt, value)])
for field, fmt, value, name in [(6,"H",1,"encryption"), (6,"H",8,"descriptor"), (8,"H",0,"method"),
                                (14,"I",0,"CRC"), (18,"I",0xffffffff,"packed size"),
                                (22,"I",0xffffffff,"unpacked size")]:
    change(name, [(field,fmt,value),(central+field+2,fmt,value)])
# Keep aggregate size valid but lie about the size of the first member.
for delta in (-1, 1):
    data = bytearray(seed)
    for offset in [22, central+24]:
        struct.pack_into("<I", data, offset, len(items[0][1])+delta)
    add("expanded member "+str(delta), bytes(data), installed=installed+delta)
run(tests)
PY
