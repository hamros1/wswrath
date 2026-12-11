module app;

import binaryio, display, fitting, mesh, mpq, vault, wrath;
import std.algorithm : canFind, all;
import std.ascii : isAlphaNum;
import std.conv : to;
import std.exception : enforce;
import std.file : mkdir, mkdirRecurse, rmdirRecurse, read, exists, getSize, remove;
import std.path : buildPath;
import std.stdio : writeln, writefln, stderr, File;
import std.string : split, toLower;
import std.getopt : getopt, config;

enum help = q"HELP
wswrath — WildStar to Wrath rigid asset tools

  list INDEX [substring]                   list archive paths (case-insensitive)
  extract INDEX ARCHIVE MEMBER NEW_FILE     extract one SHA-1-checked member
  inspect MODEL.m3 | IMAGE.tex             inspect mesh sections or texture format
  inspect INDEX ARCHIVE MEMBER              inspect an archived M3 or TEX in memory
  texture IMAGE.tex NEW_FILE.blp            convert a supported v3 texture
  icon ICON.tex STAGING_DIR ICON_NAME         write Interface/Icons/ICON_NAME.blp
  display BASE.dbc DONOR_ID NEW_ID NAME NEW_FILE.dbc [ICON_NAME]
                                           clone a weapon appearance for NAME
  pack STAGING_DIR NEW_FILE.MPQ             package the staged client files
  weapon MODEL.m3 IMAGE.tex NEW_DIR NAME [mesh-index] [scale]
                                           write M2, SKIN and BLP under NEW_DIR
  shoulder MODEL.m3 IMAGE.tex DONOR.m2 STAGING_DIR NAME [--mesh=N] [--mirror-y]
           [--anchors=S0,S1,S2,D0,D1,D2]   fit one shoulder and export M2, SKIN and BLP
  points MODEL.m3 [mesh-index] | DONOR.m2   list landmark indices and XYZ in Wrath space
  shoulder-display BASE.dbc DONOR_ID NEW_ID LEFT_NAME RIGHT_NAME NEW_FILE.dbc [ICON_NAME]
HELP";

Bytes load(string path)
{
    enforce(getSize(path) <= 512UL*1024*1024, "Input exceeds 512 MiB");
    return cast(Bytes)read(path);
}

void saveNew(string path, Bytes data)
{
    auto f = File(path, "wbx");
    scope(failure) { if (exists(path)) remove(path); }
    f.rawWrite(data);
    f.close();
}

void checkName(string name)
{
    enforce(name.length > 0 && name.length <= 64 &&
            name.all!(c => isAlphaNum(c) || c == '_' || c == '-'), "Use 1 to 64 ASCII letters, digits, underscores or hyphens");
}

void saveEquipment(string root, string component, string name, Mesh geo, Bytes tex)
{
    auto texturePath = "Item\\ObjectComponents\\" ~ component ~ "\\" ~ name ~ ".blp";
    auto model = writeModel(geo, name, texturePath, 0);
    auto dir = buildPath(root, "Item", "ObjectComponents", component);
    mkdirRecurse(dir);
    auto stem = buildPath(dir, name);
    saveNew(stem ~ ".m2", model.model);
    scope(failure) remove(stem ~ ".m2");
    saveNew(stem ~ "00.skin", model.skin);
    scope(failure) remove(stem ~ "00.skin");
    saveNew(stem ~ ".blp", tex);
    scope(failure) remove(stem ~ ".blp");
    writefln("%s vertices, %s triangles -> %s", geo.vertices.length, geo.indices.length/3, dir);
}

void run(string[] args)
{
    if (args.length < 2 || args[1] == "--help") { writeln(help); return; }
    switch (args[1])
    {
    case "list":
        enforce(args.length == 3 || args.length == 4, help);
        auto term = args.length == 4 ? args[3].toLower : "";
        new Catalog(args[2]).walk((e) {
            if (e.path.toLower.canFind(term)) writeln(e.path);
        });
        break;
    case "extract":
        enforce(args.length == 6, help);
        saveNew(args[5], extract(args[3], new Catalog(args[2]).find(args[4])));
        break;
    case "inspect":
        enforce(args.length == 3 || args.length == 5, help);
        auto bytes = args.length == 3 ? load(args[2]) :
            extract(args[3], new Catalog(args[2]).find(args[4]));
        if (bytes.length >= 4 && number!uint(bytes,0) == 0x474658)
        {
            enforce(bytes.length >= 112, "Truncated TEX header");
            writefln("TEX v%s  %sx%s  mips %s  format %s  JPEG-family %s",
                     number!uint(bytes,4), number!uint(bytes,8), number!uint(bytes,12),
                     number!uint(bytes,24), number!uint(bytes,28), number!uint(bytes,32) != 0);
        }
        else describeMesh(bytes);
        break;
    case "texture":
        enforce(args.length == 4, help);
        saveNew(args[3], textureToBLP(load(args[2])));
        break;
    case "icon":
        enforce(args.length == 5, help);
        checkName(args[4]);
        auto input = load(args[2]);
        enforce(number!uint(input, 8) == number!uint(input, 12), "Use a square inventory icon");
        auto icon = textureToBLP(input);
        auto dir = buildPath(args[3], "Interface", "Icons");
        mkdirRecurse(dir);
        saveNew(buildPath(dir, args[4] ~ ".blp"), icon);
        break;
    case "display":
        enforce(args.length == 7 || args.length == 8, help);
        checkName(args[5]);
        auto iconName = args.length == 8 ? args[7] : "";
        if (args.length == 8) checkName(iconName);
        saveNew(args[6], addDisplay(load(args[2]), args[3].to!uint, args[4].to!uint, args[5], iconName));
        break;
    case "pack":
        enforce(args.length == 4, help);
        saveNew(args[3], packDirectory(args[2]));
        break;
    case "points":
        enforce(args.length == 3 || args.length == 4, help);
        auto data = load(args[2]);
        Vec3[] points;
        if (span(data, 0, 4) == cast(Bytes)"MD20")
        {
            enforce(args.length == 3, "Reference indices use the full M2 vertex array");
            points = referencePositions(data);
        }
        else points = meshPositions(readMesh(data, args.length == 4 ? args[3].to!size_t : 0, 1));
        foreach (i, p; points) writefln("%s %s %s %s", i, p[0], p[1], p[2]);
        break;
    case "shoulder":
        size_t selection = 0;
        bool mirror;
        string anchors;
        getopt(args, config.caseSensitive, "mesh", &selection, "mirror-y", &mirror, "anchors", &anchors);
        enforce(args.length == 7, help);
        checkName(args[6]);
        size_t[] indices;
        if (anchors !is null)
        {
            auto parts = anchors.split(",");
            enforce(parts.length == 6, "Expected --anchors=S0,S1,S2,D0,D1,D2");
            foreach (part; parts) indices ~= part.to!size_t;
        }
        auto geo = readMesh(load(args[2]), selection, 1);
        auto scale = fitShoulder(geo, referencePositions(load(args[4])), indices, mirror);
        saveEquipment(args[5], "Shoulder", args[6], geo, textureToBLP(load(args[3])));
        writefln("%s fit, uniform scale %g", indices.length ? "Landmark" : "Bounds", scale);
        break;
    case "shoulder-display":
        enforce(args.length == 8 || args.length == 9, help);
        checkName(args[5]);
        checkName(args[6]);
        auto iconName = args.length == 9 ? args[8] : "";
        if (args.length == 9) checkName(iconName);
        saveNew(args[7], addDisplay(load(args[2]), args[3].to!uint, args[4].to!uint,
                                   args[5], iconName, args[6]));
        break;
    case "weapon":
        enforce(args.length >= 6 && args.length <= 8, help);
        auto name = args[5];
        checkName(name);
        auto selection = args.length >= 7 ? args[6].to!size_t : 0;
        auto scale = args.length == 8 ? args[7].to!float : 1f;
        auto geo = readMesh(load(args[2]), selection, scale);
        auto tex = textureToBLP(load(args[3]));
        auto root = args[4];
        enforce(!exists(root), "Output directory already exists");
        mkdir(root);
        scope(failure) rmdirRecurse(root);
        saveEquipment(root, "Weapon", name, geo, tex);
        break;
    default: throw new Exception(help);
    }
}

int main(string[] args)
{
    try { run(args); return 0; }
    catch (Exception e) { stderr.writeln("wswrath: ", e.msg); return 1; }
}
