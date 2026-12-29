#!/usr/bin/env python3
"""Small adversarial checks for the offline coverage audit. No network or project writes."""
from contextlib import closing
import gzip
from pathlib import Path
import sqlite3
import tempfile
import unittest
import zlib

from check_coverage10 import reachable, scenes, table, tiles, vector


# A single nonempty feature envelope, layer "roads", extent 4096, version 2.
LAYER = b"\x0a\x05roads\x12\x02\x18\x01\x28\x80\x20\x78\x02"
PBF = b"\x1a" + bytes([len(LAYER)]) + LAYER
LAYERS = {"roads": (1, 2)}


class CoverageChecks(unittest.TestCase):
    def test_gzip_and_vector_framing(self):
        valid = gzip.compress(PBF)
        self.assertEqual(vector(valid, LAYERS, 1), (PBF, {"roads": 1}))
        for packed in (valid[:-1], valid + valid, gzip.compress(b""), gzip.compress(PBF[:-1]),
                       gzip.compress(PBF + PBF), gzip.compress(PBF.replace(b"roads", b"other")),
                       gzip.compress(PBF.replace(b"\x78\x02", b"\x78\x01")), gzip.compress(b"\x80" * 12)):
            with self.subTest(data=packed), self.assertRaises((ValueError, zlib.error)):
                vector(packed, LAYERS, 1)
        with self.assertRaises(ValueError):
            vector(valid, LAYERS, 3)

    def test_xyz_and_sparse_bounds(self):
        # Northern row 1 in TMS must become row 0 in XYZ at z1.
        region = {"minzoom": 1, "maxzoom": 1, "bounds": [-1, 5, 1, 10], "counts": {"tiles": 1}}
        with closing(sqlite3.connect(":memory:")) as db, tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            db.execute("CREATE TABLE tiles(zoom_level,tile_column,tile_row,tile_data)")
            db.execute("INSERT INTO tiles VALUES(1,1,1,?)", (gzip.compress(PBF),))
            path = root / "1/1/0.pbf"
            path.parent.mkdir(parents=True)
            path.write_bytes(PBF)
            zooms, report = tiles(db, region, LAYERS, root)
            self.assertEqual(zooms, {1: {(1, 0)}})
            self.assertEqual(report["levels"][1]["absent"], 1)
            with self.assertRaisesRegex(ValueError, "missing XYZ"):
                scenes(db, region, [{"id": "ksa", "center": [-0.5, 7], "zoom": 1}], zooms)
            path.write_bytes(PBF[:-1] + b"\x01")
            with self.assertRaisesRegex(ValueError, "Different staged tile"):
                tiles(db, region, LAYERS, root)
            db.execute("UPDATE tiles SET tile_row=2")
            with self.assertRaisesRegex(ValueError, "Invalid TMS"):
                tiles(db, region, LAYERS, None)

    def test_directed_reachability(self):
        # No reverse transition or jump across a blocked edge is implied.
        offsets, arcs = [0, 1, 2, 2, 3], [1, 2, 1]
        self.assertEqual(reachable([0], offsets, arcs, [1, 1, 1, 1]), b"\x01\x01\x01\x00")
        self.assertEqual(reachable([0], offsets, arcs, [1, 0, 1, 1]), b"\x01\x00\x00\x00")
        self.assertEqual(reachable([2], offsets, arcs, [1, 1, 1, 1]), b"\x00\x00\x01\x00")
        with self.assertRaises(ValueError):
            table([0, 2, 1, 2], 0, 3, 2)


if __name__ == "__main__":
    unittest.main()
