"""Check skeletal playback and moving armor contacts with original geometry."""
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest


from test_cli import CLI, texture_fixture


class ArmorPreviewTest(unittest.TestCase):
    def test_motion_and_contacts(self):
        project = Path(__file__).resolve().parents[1]
        with tempfile.TemporaryDirectory() as work:
            exe = Path(work) / "armor-preview-tests"
            subprocess.run(
                ["dmd", "-i", "-O", "-I" + str(project / "source"),
                 "-I" + str(project / "viewer"), "-of=" + str(exe),
                 str(project / "tests" / "armor_preview.d")], cwd=work, check=True)
            library = os.environ.get("WSWRATH_CHARACTERS")
            if not library:
                subprocess.run([exe], check=True)
                return

            # A staged wearable with a male-only torso and a universal cloak.
            # Generate both through the same export commands used for real items.
            root = Path(work)
            stage = root / "stage"
            dbc_dir = stage / "DBFilesClient"
            dbc_dir.mkdir(parents=True)
            row = bytearray(100)
            struct.pack_into("<I", row, 0, 40)
            (root / "base.dbc").write_bytes(
                struct.pack("<4s4I", b"WDBC", 1, 25, 100, 1) + row + bytes(1))
            (root / "art.tex").write_bytes(texture_fixture(0)[0])
            def export(*args):
                subprocess.run([CLI, *args], cwd=root, check=True, stdout=subprocess.DEVNULL)
            export("armor-texture", "TU", "art.tex", stage, "Coat", "M")
            export("armor-texture", "cape", "art.tex", stage, "Cape")
            export("armor-display", "chest", "base.dbc", "40", "41", "Coat", "coat.dbc", "TU")
            export("armor-display", "cloak", "coat.dbc", "40", "42", "Cape",
                   dbc_dir / "ItemDisplayInfo.dbc")
            args = [exe, library, stage]
            if os.environ.get("WSWRATH_PATCH") and os.environ.get("WSWRATH_WOW_DATA"):
                args.append(os.environ["WSWRATH_PATCH"])
            subprocess.run(args, check=True)
