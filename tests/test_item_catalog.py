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
import itemcatalog, mesh, std.algorithm, std.string;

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
    assert(!catalog.search("definitely-no-such-entry-zzz", false).length);
}
''')
            subprocess.run(["dmd", "-i", "-O", "-I" + str(project / "source"),
                            "-I" + str(project / "viewer"), "-of=" + str(exe), str(source)],
                           cwd=work, check=True)
            subprocess.run([exe, os.environ["WSWRATH_PATCH"]], check=True)
