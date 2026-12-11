"""Check the real build-16042 joins when local WildStar archives are supplied."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


class WildStarCatalogTest(unittest.TestCase):
    @unittest.skipUnless(os.environ.get("WSWRATH_PATCH"), "requires a local WildStar Patch archive set")
    def test_items_and_variants(self):
        project = Path(__file__).resolve().parents[1]
        with tempfile.TemporaryDirectory() as work:
            exe = Path(work) / "catalog-test"
            source = Path(work) / "probe.d"
            source.write_text(r'''
module probe;
import itemcatalog, mesh, diffuse, materials, std.algorithm, std.string;

void main(string[] args)
{
    auto catalog = new WildStarItems(args[1]);
    auto allItems = catalog.search("", false);
    auto modeled = catalog.search("", true);
    assert(allItems.length > modeled.length && modeled.length > 1000);
    SourceItem find(string id)
    {
        foreach (index; catalog.search(id, true))
            if (catalog.items[index].idText == id) return catalog.items[index];
        assert(false, "Missing item " ~ id);
    }
    auto menu=catalog.availableSets(modeled);
    foreach(name;catalog.sets) assert(menu.get(name,0)>0);
    assert(!catalog.availableSets(catalog.search("",true,"Weapons")).length);
    size_t[size_t] copies;
    auto unique=catalog.uniqueLooks(modeled,copies);
    assert(unique.length<modeled.length/2);
    size_t total;
    foreach(i;unique) total+=copies[i];
    assert(total==modeled.length);
    auto raid=catalog.search("dagger",true,"Weapons","",GearView.raidArt);
    assert(raid.any!(i => catalog.items[i].id==90233));
    foreach(i;raid) assert(catalog.items[i].raidArt && catalog.items[i].destination=="Dagger");
    auto endgame=catalog.search("",true,"Armor","",GearView.level50);
    assert(endgame.length && catalog.availableSets(endgame).length);
    auto ranked=catalog.uniqueLooks(endgame,copies,true);
    foreach(n,i;ranked)
    {
        auto item=catalog.items[i];
        assert(item.requiredLevel==50 && item.destination.length);
        if(n) {
            auto prev=catalog.items[ranked[n-1]];
            assert(prev.quality>item.quality || prev.quality==item.quality && prev.power>=item.power);
        }
    }
    assert(find("7385").display==3860);
    auto weapon = find("28188");
    auto model = catalog.appearances[weapon.display].models[0];
    assert(sectionCount(catalog.read(model.path)) == 3);
    assert(model.color.length && catalog.read(model.color).length);
    if (catalog.english)
    {
        assert(weapon.name.canFind("Fleetblade"));
        auto hits = catalog.search("FLEETBLADE greatsword", true);
        assert(hits.any!(i => catalog.items[i].id == weapon.id));
    }
    auto shoulders = find("35145");
    auto parts = catalog.appearances[shoulders.display].models;
    assert(parts.any!(m => m.path.toLower.endsWith("_human_f.m3")));
    assert(parts.any!(m => m.path.toLower.endsWith("_chua_m.m3")));
    // Two display records share a chest mesh but supply different split color maps.
    auto plain = catalog.appearances[4436].models[0];
    auto alternate = catalog.appearances[4442].models[0];
    assert(plain.path == alternate.path);
    auto tiles = catalog.armorParts(plain);
    assert(tiles.length == 3 && tiles.any!(p => p.tile.name == "Armor_Sleeves"));
    auto atlas = Diffuse(catalog.armorTexture(tiles));
    foreach (p; tiles)
    {
        auto src = Diffuse(catalog.read(p.member.path));
        auto t = p.tile;
        assert(atlas.sample((t.x + t.endX) / 2048.0, (t.y + t.endY) / 2048.0) == src.sample(0.5, 0.5));
    }
    assert(catalog.armorParts(alternate)[0].member.hash != tiles[0].member.hash);
    foreach (m; catalog.appearances[1384].models)
    {
        auto boots = catalog.armorParts(m);
        if (m.path.toLower.endsWith("_f.m3")) assert(boots[0].member.path.toLower.canFind("_f_color."));
        if (m.path.toLower.endsWith("_m.m3")) assert(boots[0].member.path.toLower.canFind("_m_color."));
    }
    auto sabatons=find("28120");
    auto boots=catalog.appearances[sabatons.display].models;
    assert(boots[preferredVariant(boots,"Human",false)].path.toLower.endsWith("_human_m.m3"));
    assert(boots[preferredVariant(boots,"Orc",true)].path.toLower.endsWith("_human_f.m3"));
    auto coat = find("22593");
    assert(coat.category=="Armor" && coat.sets.length);
    auto mates=catalog.search("",true,"Armor",coat.sets[0]);
    assert(mates.any!(n => catalog.items[n].display != coat.display));
    auto allModels=catalog.search("",true,"Archive / All models");
    assert(allModels.length>10000 && catalog.search("",true,"Archive / Creature").length>0);
    foreach(n;allModels) assert(catalog.items[n].rawPath.length);
    auto dyeParts=catalog.armorParts(plain,plain.dyeMap);
    auto normalParts=catalog.armorParts(plain,plain.normalMap);
    assert(dyeParts.length==3 && normalParts.length==3);
    auto mask=Diffuse(catalog.armorTexture(dyeParts));
    auto dyed=Diffuse(dyeTexture(atlas,mask,catalog.dyeRamp,[1u,0u,0u]));
    size_t altered, kept;
    foreach (y;0..64) foreach(x;0..64)
    {
        auto u=(x+0.5)/64, v=(y+0.5)/64, m=mask.sample(u,v);
        auto before=atlas.sample(u,v), after=dyed.sample(u,v);
        if(m[3] && m[0]<85) altered+=before!=after;
        else { assert(before==after); ++kept; }
    }
    assert(altered && kept);
    auto helm=catalog.appearances[4750].models[0];
    auto bytes=catalog.read(helm.path); auto tex=texturePaths(bytes);
    assert(sectionTextures(bytes,4,tex).color.toLower.endsWith("holo_color.tex"));
    assert(sectionTextures(bytes,0,tex).color!=sectionTextures(bytes,4,tex).color);
    assert(!catalog.search("definitely-no-such-entry-zzz", false).length);
}
''')
            subprocess.run(["dmd", "-i", "-O", "-I" + str(project / "source"),
                            "-I" + str(project / "viewer"), "-of=" + str(exe), str(source)],
                           cwd=work, check=True)
            subprocess.run([exe, os.environ["WSWRATH_PATCH"]], check=True)
