"""Generate original fixtures and exercise the compiled D executable."""
import hashlib
import lzma
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest
import zlib

CLI = Path(__file__).resolve().parents[1] / "bin" / "wswrath"


def write_at(buffer, position, fmt, *values):
    struct.pack_into("<" + fmt, buffer, position, *values)


def u32(buffer, position):
    return struct.unpack_from("<I", buffer, position)[0]


def model_fixture(packed=False):
    # The second section has local indices and starts halfway into both streams.
    stride = 10 if packed else 16
    geom = 0x630
    base = geom + 0xd0
    vertices = 6 * stride
    indices = vertices
    meshes = indices + 12
    data = bytearray(base + meshes + 224)
    write_at(data, 0, "4sI", b"LDOM", 100)
    write_at(data, 0x250, "QQ", 1, 0)
    write_at(data, geom + 24, "IHH", 6, stride, 0x101)
    data[geom+32] = 2 if packed else 1
    data[geom+40] = 5
    data[geom+51] = stride - 4
    write_at(data, geom+56, "QQ", vertices, 0)
    write_at(data, geom+104, "IBB", 6, 2, 1)
    write_at(data, geom+112, "QQ", 12, indices)
    write_at(data, geom+128, "QQ", 2, meshes)
    for i, xyz in enumerate([(0,0,0), (1,0,0), (0,1,0)] * 2):
        point = list(xyz)
        if i >= 3:
            point[0] += 2
        if packed:
            write_at(data, base+i*stride, "3h", *(v*1024 for v in point))
        else:
            write_at(data, base+i*stride, "3f", *point)
        write_at(data, base+(i+1)*stride-4, "2e", xyz[0], xyz[1])
    write_at(data, base+indices, "6H", 0,1,2,0,1,2)
    for i in range(2):
        write_at(data, base+meshes+i*112, "4I", i*3, i*3, 3, 3)
    return data


def texture_fixture(fmt):
    data = bytearray(112)
    write_at(data, 0, "8I", 0x474658, 3, 8, 8, 1, 1, 4, fmt)
    small, large = (64,256) if fmt == 0 else (8,32) if fmt == 13 else (16,64)
    tiny, mid = (4,16) if fmt == 0 else (small,small)
    return data + bytes([7])*tiny + bytes([11])*mid + bytes([17])*small + bytes([69])*large, small, large


def pack_fixture(records):
    payload = bytearray(0x230)
    offsets = [(0,0)]
    for record in records:
        offsets.append((len(payload), len(record)))
        payload.extend(record)
    table_at = len(payload)
    for start, size in offsets:
        payload.extend(struct.pack("<QQ", start, size))
    write_at(payload, 0, "4sI", b"KCAP",1)
    write_at(payload, 0x218, "QI", table_at, len(offsets))
    write_at(payload, 0x228, "Q", 1)
    return payload


class ExportTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def cli(self, *args, ok=True):
        result = subprocess.run([CLI, *map(str,args)], cwd=self.root, capture_output=True)
        self.assertEqual(result.returncode == 0, ok, result.stderr)
        return result.stdout

    def test_rigid_material_export(self):
        (self.root/"test.m3").write_bytes(model_fixture(True))
        (self.root/"source.tex").write_bytes(texture_fixture(0)[0])
        self.cli("weapon", "test.m3", "source.tex", "stage", "Glow", "1",
                 "--glow=source.tex", "--normal=source.tex")
        assets = self.root/"stage/Item/ObjectComponents/Weapon"
        m = (assets/"Glow.m2").read_bytes()
        skin = (assets/"Glow00.skin").read_bytes()
        def u32(data, offset):
            return struct.unpack_from("<I", data, offset)[0]
        self.assertEqual(u32(m, u32(m, 0x18)), 2400)
        self.assertEqual(u32(m, 0x50), 2)
        self.assertEqual(u32(skin, 36), 2)
        weight = u32(m, 0x5c) + 20
        self.assertEqual(struct.unpack_from("<HH", m, weight), (1, 0))
        values = u32(m, weight + 16)
        self.assertEqual(u32(m, values), 3)
        self.assertEqual(struct.unpack_from("<3H", m, u32(m, values + 4)), (8192, 24575, 8192))
        self.assertTrue((assets/"Glow_Glow.blp").is_file())

    def test_pipeline(self):
        for packed in (True,False):
            (self.root/"test.m3").write_bytes(model_fixture(packed))
            (self.root/"color.tex").write_bytes(texture_fixture(0)[0])
            self.assertIn(b"mesh 1", self.cli("inspect","test.m3"))
            stage = "stage" + str(packed)
            self.cli("weapon", "test.m3", "color.tex", stage, "Probe", 1, 2)
            assets = self.root/stage/"Item/ObjectComponents/Weapon"
            m = (assets/"Probe.m2").read_bytes()
            s = (assets/"Probe00.skin").read_bytes()
            self.assertEqual(m[:8], b"MD20\x08\x01\0\0")
            count, pos = struct.unpack_from("<2I",m,0x3c)
            self.assertEqual(count,3)
            self.assertEqual(struct.unpack_from("<3f",m,pos),(4,0,0))
            self.assertEqual(struct.unpack_from("<3f",m,pos+96),(4,0,2))
            self.assertEqual(struct.unpack_from("<3f",m,pos+20),(0,-1,0))
            self.assertEqual(m[pos+12:pos+16],bytes([255,0,0,0]))
            weight = u32(m,0x5c)
            weight_keys = u32(m, weight+16)
            self.assertEqual(struct.unpack_from("<h",m,u32(m,weight_keys+4))[0],32767)
            self.assertEqual(struct.unpack_from("<H",m,u32(m,0x94))[0],0)
            self.assertEqual(s[:4],b"SKIN")
            self.assertEqual(struct.unpack_from("<3H",s,u32(s,16)),(0,1,2))
            texrecord = u32(m,0x54)
            texpath = u32(m,texrecord+12)
            self.assertEqual(m[texpath:].split(b'\0')[0], b'Item\\ObjectComponents\\Weapon\\Probe.blp')
            self.cli("weapon","test.m3","color.tex",stage,"Probe",ok=False)
        dbdir = self.root/stage/"DBFilesClient"
        dbdir.mkdir()
        icon_strings = b"\0INV_Donor\0INV_Alternate\0"
        original = bytearray(120) + icon_strings
        write_at(original,0,"4s4I",b"WDBC",1,25,100,len(icon_strings))
        write_at(original,40,"II",1,11)
        write_at(original,20,"I",123)
        (self.root/"base.dbc").write_bytes(original)
        target = dbdir/"ItemDisplayInfo.dbc"
        self.cli("display","base.dbc",123,987,"Probe","default.dbc")
        dbc = (self.root/"default.dbc").read_bytes()
        self.assertEqual(struct.unpack_from("<2I",dbc,140),(1,11))
        self.assertEqual(dbc[20:120], original[20:120])
        self.assertEqual((u32(dbc,120),dbc[220+u32(dbc,124):]),(987,b"Probe.mdx\0"))
        (self.root/"icon.tex").write_bytes(texture_fixture(13)[0])
        self.cli("icon","icon.tex",stage,"../bad",ok=False)
        self.cli("icon","icon.tex",stage,"INV_Probe")
        self.cli("icon","color.tex",stage,"INV_Probe",ok=False)
        icon = (self.root/stage/"Interface/Icons/INV_Probe.blp").read_bytes()
        self.assertEqual((icon[:4],icon[8]),(b"BLP2",2))
        self.cli("display","base.dbc",123,987,"Probe",target,"INV_Probe")
        dbc = target.read_bytes()
        self.assertEqual(dbc[20:120],original[20:120])
        self.assertEqual(dbc[220+u32(dbc,140):],b"INV_Probe\0")
        self.assertEqual(u32(dbc,144),11)
        self.assertEqual(u32(dbc,16),len(dbc)-220)
        self.cli("display",target,123,987,"Probe","bad.dbc",ok=False)
        self.cli("pack",stage,"test.mpq")
        self.cli("pack",stage,"second.mpq")
        mpq = (self.root/"test.mpq").read_bytes()
        self.assertEqual(mpq[:4],b"MPQ\x1a")
        self.assertEqual(u32(mpq,8),len(mpq))
        self.assertEqual(mpq,(self.root/"second.mpq").read_bytes())
        if "SMPQ" in os.environ:
            out = self.root/"unpacked"
            out.mkdir()
            subprocess.run([os.environ["SMPQ"],"-x",self.root/"test.mpq"],cwd=out,check=True)
            for original in (self.root/stage).rglob("*"):
                if original.is_file():
                    self.assertEqual((out/original.relative_to(self.root/stage)).read_bytes(),original.read_bytes())

    def test_weapon_enchant_attachments(self):
        (self.root/"test.m3").write_bytes(model_fixture())
        (self.root/"color.tex").write_bytes(texture_fixture(0)[0])
        def export(stage, *options, ok=True):
            self.cli("weapon","test.m3","color.tex",stage,"Blade",1,2,*options,ok=ok)
            return self.root/stage/"Item/ObjectComponents/Weapon/Blade.m2"

        plain = export("plain").read_bytes()
        self.assertEqual(struct.unpack_from("<4I",plain,0xf0),(0,0,0,0))
        donor = bytearray(plain)
        vertices = u32(donor,0x40)
        for i, point in enumerate([(3,7,-4),(3,11,-4),(7,7,-4)]):
            write_at(donor,vertices+i*48,"3f",*point)
        records = len(donor)
        donor.extend(bytes(80))
        # Nonidentity lookup with missing slots. Donor pivots are in model space.
        write_at(donor,u32(donor,0x30)+76,"3f",3,7,-4)
        write_at(donor,records,"IHH3f",4,0,0,4,9,-5)
        write_at(donor,records+40,"IHH3f",0,0,0,3,7,-4)
        write_at(donor,0xf0,"4I",2,records,5,len(donor))
        donor.extend(struct.pack("<5h",1,-1,-1,-1,0))
        path = self.root/"donor.m2"
        path.write_bytes(donor)

        for stage, options, positions in [
            ("bounds",[],[(4.5,0,0.5),(4,-1,1)]),
            ("anchors",["--anchors=0,1,2,0,1,2"],[(5,-0.5,0.5),(4,0,0)])]:
            output = export(stage,"--donor=donor.m2","--sockets-only",*options).read_bytes()
            n,offset,k,lookup = struct.unpack_from("<4I",output,0xf0)
            self.assertEqual((n,k),(2,5))
            self.assertEqual(struct.unpack_from("<5h",output,lookup),(1,-1,-1,-1,0))
            self.assertEqual(output[vertices:vertices+3*48],plain[vertices:vertices+3*48])
            for i, pos in enumerate(positions):
                at = offset+i*40
                self.assertEqual(struct.unpack_from("<IHH3f",output,at),((4,0)[i],0,0,*pos))
                self.assertEqual(struct.unpack_from("<Hh",output,at+20),(0,-1))
                for desc,fmt,expected in [(at+24,"I",0),(at+32,"B",1)]:
                    self.assertEqual(u32(output,desc),1)
                    sub = u32(output,desc+4)
                    self.assertEqual(u32(output,sub),1)
                    self.assertEqual(struct.unpack_from("<"+fmt,output,u32(output,sub+4))[0],expected)
        # Rotate a mesh into a different donor basis. Enchant points stay in
        # the same attachment-local space as the exported vertices.
        rotated = bytearray(donor)
        for i in range(3):
            x,y,z = struct.unpack_from("<3f",plain,vertices+48*i)
            write_at(rotated,vertices+48*i,"3f",2*y,2*z,2*x)
        path.write_bytes(rotated)
        output = export("oriented","--donor=donor.m2").read_bytes()
        for i in range(3):
            p = struct.unpack_from("<3f",output,vertices+48*i)
            expected = struct.unpack_from("<3f",rotated,vertices+48*i)
            for x,y in zip(p,expected):
                self.assertAlmostEqual(x,y,places=5)
        for i in range(2):
            self.assertEqual(struct.unpack_from("<3f", output,u32(output,0xf4)+40*i+8),
                             struct.unpack_from("<3f", rotated,records+40*i+8))
        path.write_bytes(donor)
        for offset,fmt,value in [(0xf4,"I",len(donor)), (records+8,"f",float("nan")),
                                 (records+4,"H",99), (len(donor)-2,"h",9)]:
            bad = bytearray(donor)
            write_at(bad,offset,fmt,value)
            path.write_bytes(bad)
            export("bad","--donor=donor.m2",ok=False)
            self.assertFalse((self.root/"bad").exists())
        path.write_bytes(plain)
        export("bad","--donor=donor.m2",ok=False)
        export("bad","--anchors=0,1,2,0,1,2",ok=False)
        path.write_bytes(donor)
        export("bad","--donor=donor.m2","--anchors=0,1,2,0,1,1",ok=False)
        self.assertFalse((self.root/"bad").exists())

    def test_shoulder_fit(self):
        # The second source section maps to a triangle in the Wrath XY plane.
        source = model_fixture()
        for i, xyz in enumerate([(2,-1,-1), (3,-1,-1), (2,-1,-2)]):
            write_at(source, 0x630+0xd0+(3+i)*16, "3f", *xyz)
        (self.root/"source.m3").write_bytes(source)
        (self.root/"color.tex").write_bytes(texture_fixture(0)[0])
        donor = bytearray(304+3*48)
        write_at(donor,0,"4sI",b"MD20",264)
        write_at(donor,0x3c,"II",3,304)
        targets = [(5,-2,7), (5,-2,10), (8,-2,7)]
        for i, xyz in enumerate(targets):
            write_at(donor,304+i*48,"3f",*xyz)
        (self.root/"donor.m2").write_bytes(donor)
        self.assertEqual(self.cli("points","source.m3",1).splitlines()[0],b"0 2 1 -1")
        self.assertEqual(self.cli("points","donor.m2").splitlines()[2],b"2 8 -2 7")
        fit = ("shoulder","source.m3","color.tex","donor.m2","stage")
        assets = self.root/"stage/Item/ObjectComponents/Shoulder"
        self.cli(*fit,"Left","--mesh=1","--anchors=0,1,2,0,1,2")
        left = (assets/"Left.m2").read_bytes()
        first = u32(left,0x40)
        for i, target in enumerate(targets):
            self.assertEqual(struct.unpack_from("<3f",left,first+48*i),target)
            self.assertEqual(struct.unpack_from("<3f",left,first+48*i+20),(0,1,0))
        self.assertIn(b"Item\\ObjectComponents\\Shoulder\\Left.blp\0",left)
        self.cli(*fit,"Right","--mesh=1","--mirror-y")
        right = (assets/"Right.m2").read_bytes()
        first = u32(right,0x40)
        for i, target in enumerate([(5,-0.5,8.5),(8,-0.5,8.5),(5,-3.5,8.5)]):
            self.assertEqual(struct.unpack_from("<3f",right,first+48*i),target)
        skin = (assets/"Right00.skin").read_bytes()
        self.assertEqual(struct.unpack_from("<3H",skin,u32(skin,16)),(0,2,1))
        for anchors in ("0,1,1,0,1,2", "0,1,2,0,1,4", "0,1,2"):
            self.cli(*fit,"Bad","--anchors="+anchors,ok=False)
        self.assertFalse((assets/"Bad.m2").exists())
        (assets/"Taken.blp").write_bytes(b"existing")
        self.cli(*fit,"Taken",ok=False)
        self.assertEqual((assets/"Taken.blp").read_bytes(),b"existing")
        self.assertFalse((assets/"Taken.m2").exists())
        self.assertFalse((assets/"Taken00.skin").exists())
        base = bytearray(121)
        write_at(base,0,"4s4I",b"WDBC",1,25,100,1)
        write_at(base,20,"I",1057)
        (self.root/"base.dbc").write_bytes(base)
        self.cli("shoulder-display","base.dbc",1057,990002,"Left","Right","pair.dbc","INV_Test")
        dbc = (self.root/"pair.dbc").read_bytes()
        strings = dbc[220:]
        for field, expected in [(4,b"Left.mdx"),(8,b"Right.mdx"),(20,b"INV_Test")]:
            self.assertEqual(strings[u32(dbc,120+field):].split(b"\0")[0],expected)
        self.assertEqual(dbc[20:120],base[20:120])

    def test_armor_slots(self):
        donor = bytearray(122)
        write_at(donor,0,"4s4I",b"WDBC",1,25,100,2)
        donor[-2:] = b"\0\0"
        write_at(donor,20,"I",123)
        write_at(donor,20+7*4,"3I",1,2,3)
        write_at(donor,20+15*4,"8I",*([1]*8))
        (self.root/"base.dbc").write_bytes(donor)
        (self.root/"art.tex").write_bytes(texture_fixture(0)[0])
        slots = {"chest":["AU","AL","TU","TL"], "robe":["TU","TL","LU","LL"],
                 "shirt":["TU","TL"], "tabard":["TU","TL"], "belt":["LU"],
                 "legs":["LU","LL"], "boots":["LL","FO"], "bracers":["AL"],
                 "gloves":["AL","HA"], "cloak":[], "head":[], "shield":[], "offhand":[],
                 "neck":[], "ring":[], "relic":[], "trinket":[]}
        regions = ["AU","AL","HA","TU","TL","LU","LL","FO"]
        for slot, selected in slots.items():
            dest = self.root/(slot+".dbc")
            self.cli("armor-display",slot,"base.dbc",123,124,"Test",dest,*selected,"--icon=INV_Test")
            dbc = dest.read_bytes()
            row = struct.unpack_from("<25I",dbc,120)
            strings = dbc[220:]
            def field(i):
                return strings[row[i]:].split(b"\0")[0]
            self.assertEqual(dbc[20:120],donor[20:120])
            self.assertEqual((row[0], row[7:10], field(5)),(124,(1,2,3),b"INV_Test"))
            if selected:
                for i,region in enumerate(regions):
                    expected = ("Test_"+region).encode() if region in selected else b""
                    self.assertEqual(field(15+i),expected)
            elif slot == "cloak":
                self.assertEqual(field(3),b"Test")
            elif slot in ("head","offhand","shield"):
                self.assertEqual(field(1),b"Test.mdx")
            else:
                self.assertEqual(row[15:23],(1,)*8)
        for key,folder in zip(regions,["ArmUpper","ArmLower","Hand","TorsoUpper","TorsoLower",
                                       "LegUpper","LegLower","Foot"]):
            self.cli("armor-texture",key,"art.tex","stage","Test","F")
            self.assertTrue((self.root/f"stage/Item/TextureComponents/{folder}Texture/Test_{key}_F.blp").exists())
        self.cli("armor-texture","cape","art.tex","stage","Test")
        self.assertTrue((self.root/"stage/Item/ObjectComponents/Cape/Test.blp").exists())
        self.cli("armor-display","gloves","base.dbc",123,124,"T","bad.dbc","cape",ok=False)
        self.cli("armor-texture","TU","art.tex","stage","../T",ok=False)

    def test_armor_fit_and_bake(self):
        (self.root/"source.m3").write_bytes(model_fixture())
        (self.root/"color.tex").write_bytes(texture_fixture(0)[0])
        self.cli("weapon","source.m3","color.tex","ref","Template")
        folder = self.root/"ref/Item/ObjectComponents/Weapon"
        m2 = bytearray((folder/"Template.m2").read_bytes())
        skin = folder/"Template00.skin"
        v = u32(m2,0x40)
        # A nontrivial transform and a right triangle inside the upper torso region.
        for i,(p,uv) in enumerate(zip([(3,2,7),(3,2,9),(5,2,7)],[(.5,0),(1,0),(.5,.25)])):
            write_at(m2,v+i*48,"3f",*p)
            write_at(m2,v+i*48+32,"2f",*uv)
        (self.root/"target.m2").write_bytes(m2)
        for kind,name,options in [("head","H_HuF",["--variant=HuF"]),("shield","S",[]),("offhand","O",[])]:
            self.cli(kind,"source.m3","color.tex","target.m2","stage",name[0],*options)
            part = {"head":"Head","shield":"Shield","offhand":"Weapon"}[kind]
            self.assertTrue((self.root/f"stage/Item/ObjectComponents/{part}/{name}00.skin").exists())
        self.cli("head","source.m3","color.tex","target.m2","stage","Invalid",ok=False)
        self.assertIn(b"geoset 0",self.cli("armor-sections",skin))
        command = ("armor-bake","TU","source.m3","color.tex","target.m2",skin,"stage")
        options = ("--anchors=0,1,2,0,1,2","--sections=0","--sex=M")
        for fmt, expected in [(0,bytes([1,2,3,200])),(13,bytes([0,0,255,255])),
                              (14,bytes([0,0,255,119])),(15,bytes([0,0,255,77]))]:
            image = bytearray(112)
            write_at(image,0,"8I",0x474658,3,4,4,1,1,1,fmt)
            color = struct.pack("<HHI",0xf800,0,0)
            if fmt == 0:
                # The bottom-right of the source differs from its top-left.
                data = expected*2 + bytes([4,5,6,7])*2
                data *= 4
            elif fmt == 13:
                data = color
            elif fmt == 14:
                data = bytes([0x77])*8 + color
            else:
                data = bytes([77,0,0,0,0,0,0,0]) + color
            (self.root/"color.tex").write_bytes(image + data)
            self.cli(*command,"Test"+str(fmt),*options)
            path = self.root/f"stage/Item/TextureComponents/TorsoUpperTexture/Test{fmt}_TU_M.blp"
            blp = path.read_bytes()
            self.assertEqual(struct.unpack_from("<II",blp,12),(256,128))
            self.assertEqual(blp[8:12], bytes([1,8,0,1]))
            offset = 1172
            for level in range(9):
                size = max(1, 256 >> level) * max(1, 128 >> level) * 2
                self.assertEqual((u32(blp, 20+4*level), u32(blp, 84+4*level)), (offset, size))
                offset += size
            self.assertEqual(offset, len(blp))
            def pixel(i):
                at = 148 + 4*blp[1172+i]
                return blp[at:at+3] + bytes([blp[1172+256*128+i]])
            self.assertEqual(pixel(0),expected)
            self.assertEqual(pixel(256*128-1)[3],0)
            if fmt == 0:
                self.assertEqual(pixel(160),bytes([4,5,6,7]))
        # Exercise the spatial index with enough source triangles to split a node.
        source = model_fixture()
        header = 0x630
        start = header + 0xd0 + 96 + 12
        source[start:start] = struct.pack("<3H",0,1,2)*9
        write_at(source,header+104,"I",33)
        write_at(source,header+112,"Q",66)
        write_at(source,header+136,"Q",96+66)
        write_at(source,start+54,"4I",6,0,27,3)
        (self.root/"source.m3").write_bytes(source)
        self.cli(*command,"Bounds","--sections=0","--fit-regions=TU,TL","--reach=1")
        path = self.root/"stage/Item/TextureComponents/TorsoUpperTexture/Bounds_TU_U.blp"
        self.assertTrue(any(path.read_bytes()[1172+256*128:1172+2*256*128]))
        self.cli(*command,"Bad","--sections=0","--fit-regions=FO",ok=False)
        self.cli(*command,"Bad","--sections=64","--anchors=0,1,2,0,1,2",ok=False)
        self.cli(*command,"Bad",*options,"--reach=nan",ok=False)
        self.cli("armor-bake","FO",*command[2:],"Miss",*options,ok=False)
        self.assertFalse((self.root/"stage/Item/TextureComponents/FootTexture/Miss_FO_M.blp").exists())

    def test_texture_formats_and_invalid_inputs(self):
        for fmt in (0,13,14,15):
            image, small, large = texture_fixture(fmt)
            (self.root/"test.tex").write_bytes(image)
            out = self.root/f"{fmt}.blp"
            self.cli("texture","test.tex",out)
            blp = out.read_bytes()
            self.assertEqual(blp[:4],b"BLP2")
            self.assertEqual(struct.unpack_from("<2I",blp,84),(large,small))
            self.assertEqual(blp[1172:1172+large+small],bytes([69])*large + bytes([17])*small)
            self.assertEqual(blp[11],1)
            self.assertEqual(u32(blp,32)+u32(blp,96),len(blp))
        partial = bytearray(image)
        write_at(partial,24,"I",2)
        del partial[112:112+small*2]
        (self.root/"partial.tex").write_bytes(partial)
        self.cli("texture","partial.tex","partial.blp")
        blp = (self.root/"partial.blp").read_bytes()
        self.assertEqual((blp[11],u32(blp,24),blp[1172:]),(0,0,bytes([69])*large))
        for data in (image[:-1],bytes(112)):
            (self.root/"bad.tex").write_bytes(data)
            self.cli("texture","bad.tex","bad.blp",ok=False)
            self.assertFalse((self.root/"bad.blp").exists())
        bad = model_fixture()
        write_at(bad,0x630+0xd0+96,"H",99)
        (self.root/"bad.m3").write_bytes(bad)
        self.cli("weapon","bad.m3","test.tex","badstage","Probe",ok=False)
        self.assertFalse((self.root/"badstage").exists())


    def test_jpeg_family(self):
        # Original 8x8 grayscale ramp. Reference pixels decoded independently
        # with libjpeg, using its baseline Q50 quantization and Huffman tables.
        entropy = bytes.fromhex("cad3adba715f")
        reference = bytes.fromhex("1e26323c46515c64242c37424b5662692b333e49535d69713139444f59636f76363d49535d68737b3b434f59636e7981434a56616a75808848505b66707a868e")
        for mode, side in [(0,16),(1,8),(2,8)]:
            data = bytearray(112)
            write_at(data,0,"10I",0x474658,3,side,side,1,1,1,0,1,mode)
            for i, value in enumerate([255,30,40,50] if mode == 1 else [100,0,0,255]):
                write_at(data,40+3*i,"3B",50,1,value)
            write_at(data,52,"II",1,0)
            (self.root/"sample.tex").write_bytes(data)
            self.cli("texture","sample.tex",f"mode{mode}.blp")
            pixels = (self.root/f"mode{mode}.blp").read_bytes()[1172:]
            color = bytes([50,40,30,255] if mode == 1 else [100,100,100,255])
            self.assertEqual(pixels,color*(side*side))
        # Nonconstant red channel in plain four-channel mode.
        write_at(data,36,"I",1)
        for i,value in enumerate([255,0,10,20]):
            write_at(data,40+3*i,"3B",50,i != 1,value)
        write_at(data,56,"I",len(entropy))
        (self.root/"gradient.tex").write_bytes(data+entropy)
        self.cli("texture","gradient.tex","gradient.blp")
        pixels = (self.root/"gradient.blp").read_bytes()[1172:]
        self.assertEqual(pixels[3::4],bytes([255])*64)
        self.assertTrue(all(abs(a-b) <= 1 for a,b in zip(pixels[2::4],reference)))

    def test_archive_codecs(self):
        original = b"Original fixture data. "*80
        alone = lzma.compress(original, format=lzma.FORMAT_ALONE)
        for codec, encoded in [(0,original),(1,original),(3,zlib.compress(original)),(5,alone[:5]+alone[13:])]:
            key = hashlib.sha1(encoded).digest()
            row = struct.pack("<IIQQQ20sI", 0,codec,0,len(original),len(encoded),key,0)
            directory = struct.pack("<II",0,1)+row+b"Test.bin\0"
            idx = pack_fixture([struct.pack("<4sIII",b"XDIA",1,0,2),directory])
            arc = pack_fixture([struct.pack("<4sIII",b"CRAA",2,1,2),
                struct.pack("<I20sQ",3,key,len(encoded)),encoded])
            (self.root/"client.index").write_bytes(idx)
            (self.root/"client.archive").write_bytes(arc)
            self.assertEqual(self.cli("list","client.index").strip(),b"Test.bin")
            self.cli("extract","client.index","client.archive","TEST.bin",str(codec))
            self.assertEqual((self.root/str(codec)).read_bytes(),original)


if __name__ == "__main__":
    unittest.main()
