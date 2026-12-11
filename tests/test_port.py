"""Exercise the same headless job the browser puts on the clipboard."""
import json
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest


def records(path):
    data = path.read_bytes()
    magic, count, fields, stride, strings = struct.unpack_from("<4s4I", data)
    assert magic == b"WDBC" and len(data) == 20 + count * stride + strings
    rows = struct.iter_unpack("<" + "I" * fields, data[20:20 + count * stride])
    return {row[0]: row for row in rows}


@unittest.skipUnless(all(os.environ.get(key) for key in
                         ["WSWRATH_PATCH", "WSWRATH_WOW_DATA", "WSWRATH_CHARACTERS"]),
                     "requires local WildStar, Wrath and character archives")
class PortTest(unittest.TestCase):
    def test_set_and_weapon(self):
        binary = Path(__file__).resolve().parents[1] / "bin/wswrath-viewer"
        with tempfile.TemporaryDirectory() as work:
            folder = Path(work) / "job"
            cmd = [binary, "port", "--set=Heavy 005", "--item=28188", "--variant=OrF",
                   "--characters=" + os.environ["WSWRATH_CHARACTERS"], "--out=" + str(folder)]
            subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL)
            pieces = json.loads((folder / "manifest.json").read_text())["pieces"]
            slots = {p["slot"]: p for p in pieces}
            self.assertTrue({"Head", "Shoulders", "Chest", "Pants", "Gloves", "Boots", "Two-handed sword"} <= slots.keys())
            self.assertEqual(slots["Two-handed sword"]["exportedSections"], [0, 1, 2])
            stage = folder / "stage"
            items = records(stage / "DBFilesClient/Item.dbc")
            displays = records(stage / "DBFilesClient/ItemDisplayInfo.dbc")
            for p in pieces:
                self.assertEqual(items[p["item"]][5], p["display"])
                self.assertIn(p["display"], displays)
                self.assertEqual(items[p["item"]][1:5], items[p["donorItem"]][1:5])
                self.assertEqual(items[p["item"]][6:], items[p["donorItem"]][6:])
            self.assertTrue(list((stage / "Item/ObjectComponents/Head").glob("*_OrF.m2")))
            self.assertEqual(len(list((stage / "Item/ObjectComponents/Shoulder").glob("*.m2"))), 2)
            weapon = next((stage / "Item/ObjectComponents/Weapon").glob("*.m2")).read_bytes()
            self.assertGreater(struct.unpack_from("<I", weapon, 0xF0)[0], 0)
            for region in ("FootTexture", "LegLowerTexture"):
                boot = list((stage / "Item/TextureComponents" / region).glob(f"WS_{slots['Boots']['item']}_*_F.blp"))
                self.assertEqual(len(boot), 1)
                blp = boot[0].read_bytes()
                at, size = struct.unpack_from("<I", blp, 20)[0], struct.unpack_from("<I", blp, 84)[0]
                width, height = struct.unpack_from("<II", blp, 12)
                self.assertEqual((width, height), (256, 64 if region == "FootTexture" else 128))
                self.assertEqual(blp[8:12], bytes([1, 8, 0, 1]))
                self.assertEqual(size, 2 * width * height)
                self.assertGreater(sum(alpha > 0 for alpha in blp[at + size//2:at + size]), 25)
            self.assertEqual((folder / "wswrath-port.MPQ").read_bytes()[:4], b"MPQ\x1a")
            failed = subprocess.run([binary, "port", "--item=28188", "--first-item=1935",
                                     "--out=" + str(Path(work) / "conflict")], capture_output=True)
            self.assertNotEqual(failed.returncode, 0)
            self.assertIn(b"already exists", failed.stderr)
            self.assertFalse((Path(work) / "conflict").exists())
