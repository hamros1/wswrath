"""Exercise the GTK viewer in a private X server and replay its picks in the CLI."""
import os
from pathlib import Path
import shlex
import shutil
import struct
import subprocess
import tempfile
import time
import unittest

from test_cli import CLI, model_fixture, texture_fixture, u32, write_at

VIEWER = CLI.with_name("wswrath-viewer")


class ViewerTest(unittest.TestCase):
    def test_pick_and_export(self):
        xvfb = os.environ.get("XVFB") or shutil.which("Xvfb")
        if not (xvfb and shutil.which("xclip")):
            self.skipTest("requires Xvfb and xclip")
        try:
            from PIL import ImageGrab
            from Xlib import X, display
            from Xlib.ext import xtest
        except ImportError:
            self.skipTest("requires Pillow and python-xlib")

        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            (root/"blade.m3").write_bytes(model_fixture())
            (root/"color.tex").write_bytes(texture_fixture(0)[0])
            subprocess.run([CLI,"weapon","blade.m3","color.tex","template","Test"],cwd=root,check=True)
            model = root/"template/Item/ObjectComponents/Weapon/Test.m2"
            donor = bytearray(model.read_bytes())
            start = len(donor)
            donor += bytes(80)
            write_at(donor,0xf0,"4I",2,start,5,len(donor))
            donor += struct.pack("<5h",1,-1,-1,-1,0)
            for i, x in enumerate([0.50,0.125]):
                write_at(donor,start+40*i,"IHH3f",4 if i==0 else 0,0,0,x,0,0.1)
            (root/"donor.m2").write_bytes(donor)
            (root/"donor00.skin").write_bytes(model.with_name("Test00.skin").read_bytes())

            server = subprocess.Popen([xvfb,"-displayfd","1","-screen","0","1280x800x24","-nolisten","tcp"],
                                      stdout=subprocess.PIPE,text=True)
            self.addCleanup(server.wait,5)
            self.addCleanup(server.terminate)
            self.addCleanup(server.stdout.close)
            address = ":"+server.stdout.readline().strip()
            env = dict(os.environ,DISPLAY=address,GDK_BACKEND="x11",NO_AT_BRIDGE="1",LC_ALL="C.UTF-8")
            conn = display.Display(address)
            self.addCleanup(conn.close)
            with subprocess.Popen([VIEWER,"blade.m3","donor.m2","--mesh=1","--scale=2"],
                                  cwd=root,env=env,stdout=subprocess.DEVNULL) as viewer:
                try:
                    deadline = time.monotonic()+8
                    while time.monotonic()<deadline:
                        self.assertIsNone(viewer.poll(),"Viewer exited before drawing")
                        windows = conn.screen().root.query_tree().children
                        window = next((w for w in windows if (w.get_wm_name() or "").startswith("Weapon fitting")),None)
                        if window:
                            im = ImageGrab.grab(xdisplay=address)
                            if im.getpixel((40,200))[:3] in [(23,35,50),(30,43,58)]:
                                break
                        time.sleep(.08)
                    else:
                        self.fail("Viewer did not draw the initial scene")
                    width = window.get_geometry().width
                    def click(x,y):
                        xtest.fake_input(conn,X.MotionNotify,x=int(x),y=int(y))
                        xtest.fake_input(conn,X.ButtonPress,detail=1)
                        xtest.fake_input(conn,X.ButtonRelease,detail=1)
                        conn.sync()
                        time.sleep(.06)

                    # Locate each originally authored triangle in the actual frame.
                    # The target palette differs from the donor palette.
                    corners = []
                    for side in range(2):
                        matches = []
                        for y in range(150,520,4):
                            for x in range(side*width//2+16,(side+1)*width//2-16,4):
                                r,g,b = im.getpixel((x,y))[:3]
                                if (side==0 and b>=g>r+40) or (side==1 and r>g>b+20 and r-g<30):
                                    matches.append((x,y))
                        self.assertTrue(matches)
                        xs,ys = zip(*matches)
                        left,right,top,bottom = min(xs),max(xs),min(ys),max(ys)
                        corners.append([(left+12,bottom-12),(right-24,bottom-9),(left+6,top+22)])
                    def gold_center(image):
                        xs = [x for x in range(20,width//2-10,2) for y in range(180,510,2)
                              if image.getpixel((x,y))[:3] == (255,199,74)]
                        self.assertTrue(xs,"Missing enchant socket markers on custom weapon")
                        return sum(xs)/len(xs)
                    initial_center = gold_center(im)
                    for i, donor_index in enumerate([1,0,2]):
                        click(*corners[0][i])
                        click(*corners[1][donor_index])
                    fitted_frame = ImageGrab.grab(xdisplay=address)
                    self.assertAlmostEqual(gold_center(fitted_frame),initial_center,delta=4)
                    click(width-65,34)
                    copied = subprocess.check_output(["xclip","-selection","clipboard","-o"],
                                                     env=env,timeout=3,text=True)
                    options = shlex.split(copied)
                    self.assertEqual(options[:4],["1","2","--donor="+str(root/"donor.m2"),"--orient-to-donor"])
                    self.assertTrue(options[4].startswith("--anchors="))
                    picks = list(map(int, options[4].split("=")[1].split(",")))
                    self.assertEqual(len(set(picks[:3])), 3)
                    self.assertEqual(len(set(picks[3:])), 3)
                    subprocess.run([CLI,"weapon","blade.m3","color.tex","export","Picked",*options],
                                   cwd=root,check=True)
                    fitted = (root/"export/Item/ObjectComponents/Weapon/Picked.m2").read_bytes()
                    array = u32(fitted,0xf4)
                    for i in range(2):
                        pos = struct.unpack_from("<3f",fitted,array+40*i+8)
                        self.assertEqual(pos,struct.unpack_from("<3f",donor,start+40*i+8))
                        p = struct.unpack_from("<3f", fitted, u32(fitted,0x40)+48*picks[i])
                        ref = struct.unpack_from("<3f", donor, u32(donor,0x40)+48*picks[3+i])
                        for x,y in zip(p, ref):
                            self.assertAlmostEqual(x,y,places=5)
                finally:
                    viewer.terminate()

            # Invalid topology must fail cleanly before entering the GTK event loop.
            (root/"donor00.skin").write_bytes(b"SKIN")
            result = subprocess.run([VIEWER,model,root/"donor.m2"],env=env,capture_output=True,timeout=5)
            self.assertNotEqual(result.returncode,0)
            self.assertIn(b"invalid binary range",result.stderr)


if __name__ == "__main__":
    unittest.main()
