"""Fetch just the HARFANG sample inputs needed by the offline converter.

Usage: python fetch_sample.py --fetch
Without --fetch this only verifies local files. No existing files are replaced.
"""

import argparse
import hashlib
import json
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.request import urlopen

root = Path(__file__).resolve().parent
rev = "615069c7b13c3d37a85fa3a09d08d96e50dd5692"
origin = f"https://raw.githubusercontent.com/harfang3d/sample-projects/{rev}/"


def get(entry):
    path, size, checksum = entry
    target = (root / path).resolve()
    if not target.is_relative_to(root):
        raise ValueError("Unsafe local path")
    absent = not target.is_file()
    if absent:
        if not options.fetch:
            raise FileNotFoundError(f"{path} missing. See NOTICE.md")
        with urlopen(origin + path, timeout=45) as stream:
            data = stream.read(size + 1)
    else:
        data = target.read_bytes()
    if len(data) != size or hashlib.sha256(data).hexdigest() != checksum:
        raise ValueError(f"Sample bytes differ at {path}. Existing files left intact.")
    if absent:
        target.parent.mkdir(parents=True, exist_ok=True)
        with target.open("xb") as stream:
            stream.write(data)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--fetch", action="store_true", help="enable downloads from official upstream"
    )
    options = parser.parse_args()
    entries = json.loads((root / "inputs.json").read_text(encoding="utf-8"))
    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(get, entries))
    print(f"{len(entries)} source files verified for {rev}.")
