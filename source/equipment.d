module equipment;

import attachments, binaryio, diffuse, mesh, wrath;
import std.algorithm : all;
import std.ascii : isAlphaNum;
import std.exception : enforce;
import std.file : exists, getSize, mkdirRecurse, read, remove;
import std.path : buildPath;
import std.stdio : File, writefln;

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

void saveEquipment(string root, string component, string name, Mesh geo, Bytes tex,
                   WeaponSockets sockets = WeaponSockets.init, Bytes glow = null)
{
    auto texturePath = "Item\\ObjectComponents\\" ~ component ~ "\\" ~ name ~ ".blp";
    auto model = writeModel(geo, name, texturePath, 0, sockets);
    ubyte[] glowBlp;
    if (glow.length)
    {
        import diffuse : Diffuse, rawBLP;
        import std.algorithm : max;
        auto map = Diffuse(glow);
        uint side = 1;
        while (side < max(map.columns,map.rows)) side *= 2;
        enforce(side <= 4096,"Glow map exceeds 4096 pixels");
        auto pixels = new ubyte[4*side*side];
        foreach(y;0..side) foreach(x;0..side)
        {
            auto i=4*(y*side+x);
            pixels[i..i+4]=map.sample((x+0.5)/side,(y+0.5)/side)[];
        }
        glowBlp = rawBLP(side,side,pixels);
        addGlow(model,texturePath[0..$-4]~"_Glow.blp");
    }
    auto dir = buildPath(root, "Item", "ObjectComponents", component);
    mkdirRecurse(dir);
    auto stem = buildPath(dir, name);
    saveNew(stem ~ ".m2", model.model);
    scope(failure) remove(stem ~ ".m2");
    saveNew(stem ~ "00.skin", model.skin);
    scope(failure) remove(stem ~ "00.skin");
    saveNew(stem ~ ".blp", tex);
    scope(failure) remove(stem ~ ".blp");
    if (glow.length) saveNew(stem ~ "_Glow.blp",glowBlp);
    writefln("%s vertices, %s triangles -> %s", geo.vertices.length, geo.indices.length/3, dir);
}
