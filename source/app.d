module app;

import binaryio, display, mesh, mpq, vault, wrath;
import std.algorithm : canFind, all;
import std.ascii : isAlphaNum;
import std.conv : to;
import std.exception : enforce;
import std.file : mkdir, mkdirRecurse, rmdirRecurse, read, exists, getSize;
import std.path : buildPath;
import std.stdio : writeln, writefln, stderr, File;
import std.string : toLower;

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
HELP";

Bytes load(string path)
{
    enforce(getSize(path) <= 512UL*1024*1024, "Input exceeds 512 MiB");
    return cast(Bytes)read(path);
}

void saveNew(string path, Bytes data)
{
    import std.file : remove;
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
    case "weapon":
        enforce(args.length >= 6 && args.length <= 8, help);
        auto name = args[5];
        checkName(name);
        auto selection = args.length >= 7 ? args[6].to!size_t : 0;
        auto scale = args.length == 8 ? args[7].to!float : 1f;
        auto geo = readMesh(load(args[2]), selection, scale);
        auto tex = textureToBLP(load(args[3]));
        string texturePath = "Item\\ObjectComponents\\Weapon\\" ~ name ~ ".blp";
        auto model = writeModel(geo, name, texturePath, 0);
        auto root = args[4];
        enforce(!exists(root), "Output directory already exists");
        mkdir(root);
        scope(failure) rmdirRecurse(root);
        auto dir = buildPath(root, "Item", "ObjectComponents", "Weapon");
        mkdirRecurse(dir);
        saveNew(buildPath(dir, name ~ ".m2"), model.model);
        saveNew(buildPath(dir, name ~ "00.skin"), model.skin);
        saveNew(buildPath(dir, name ~ ".blp"), tex);
        writefln("%s vertices, %s triangles -> %s", geo.vertices.length, geo.indices.length/3, dir);
        break;
    default: throw new Exception(help);
    }
}

int main(string[] args)
{
    try { run(args); return 0; }
    catch (Exception e) { stderr.writeln("wswrath: ", e.msg); return 1; }
}
