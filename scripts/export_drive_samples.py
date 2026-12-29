#!/usr/bin/env python3
"""Export only the pinned synthetic Spector replays as Xcode GPX waypoints.

No handset traces, passenger data or navigation instructions are read.
Without --out the command validates all six GPX documents in memory.
"""
import argparse
from datetime import datetime, timedelta, timezone
from hashlib import sha256
import json
from pathlib import Path
from xml.etree import ElementTree as ET


ROOT = Path(__file__).resolve().parents[1]
PIN = "fc98e7c608c1d2978fa96cf0ae7b19243e8809f53839c2b551393ec0bafb1f1f"
NS = "http://www.topografix.com/GPX/1/1"
START = datetime(2026, 1, 1, 12, tzinfo=timezone.utc)


def samples():
    data = (ROOT / "Spector/Resources/SpectorNavigation/scenarios.json").read_bytes()
    if sha256(data).hexdigest() != PIN:
        raise ValueError("A different replay version requires review")
    for clip in json.loads(data)["scenarios"]:
        root = ET.Element("gpx", version="1.1", creator="Spector iOS simulation", xmlns=NS)
        key = clip["region"] + "-" + clip["id"]
        meta = ET.SubElement(root, "metadata")
        ET.SubElement(meta, "name").text = "SIMULATION " + key
        previous = -1
        for frame in clip["frames"]:
            t = frame["t_ms"]
            lon, lat = frame["raw"]
            if not (-90 <= lat <= 90 and -180 <= lon <= 180 and t > previous):
                raise ValueError(key)
            previous = t
            tag = ET.SubElement(root, "wpt", lat=str(lat), lon=str(lon))
            moment = START + timedelta(milliseconds=t)
            ET.SubElement(tag, "time").text = moment.isoformat(timespec="milliseconds").replace("+00:00", "Z")
        ET.indent(root)
        xml = ET.tostring(root, encoding="utf-8", xml_declaration=True)
        waypoints = ET.fromstring(xml).findall("{" + NS + "}wpt")
        if [[float(p.get("lon")), float(p.get("lat"))] for p in waypoints] != [f["raw"] for f in clip["frames"]]:
            raise ValueError("Coordinate mismatch")
        print(key, len(waypoints), "raw fixes, destination [lon, lat]", clip["destination"])
        yield key + ".gpx", xml


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, help="New temporary directory outside the repository")
    dest = parser.parse_args().out
    docs = dict(samples())
    if len(docs) != 6:
        raise ValueError("Expected six sample files")
    if dest:
        if dest.resolve().is_relative_to(ROOT):
            parser.error("Export the GPX files outside the app project")
        dest.mkdir(parents=True, exist_ok=False)
        for filename, data in docs.items():
            (dest / filename).write_bytes(data)
