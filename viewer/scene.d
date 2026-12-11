module scene;

import attachments, binaryio, diffuse, fitting, mesh;
import std.algorithm : endsWith;
import std.conv : to;
import std.exception : enforce;
import std.file : exists, getSize, read;
import std.path : absolutePath, dirName, baseName, stripExtension, buildPath;
import std.string : join, toLower;

Bytes loadFile(string path)
{
    enforce(getSize(path) <= 512UL*1024*1024, "Input exceeds 512 MiB");
    return cast(Bytes)read(path);
}

// MPQ member names are case-insensitive, including on extraction to Linux.
string sibling(string path)
{
    import std.file : dirEntries, SpanMode;
    if (exists(path)) return path;
    foreach (entry; dirEntries(dirName(path), SpanMode.shallow))
        if (baseName(entry.name).toLower == baseName(path).toLower) return entry.name;
    return path;
}

class Weapon
{
    string path;
    Vec3[] positions, originalPositions;
    ushort[] triangles;
    float[2][] uv;
    Diffuse texture, normalMap, emission;
    bool textured;
    WeaponSockets sockets;
    size_t sections;
    size_t[] sectionIds;
    size_t section;
    float scale = 1;
    string textureFile;

    this() {} // A drawable assembled from character sections.

    void setTexture(string input)
    {
        auto data = loadFile(input);
        auto loaded = input.toLower.endsWith(".tex") ? Diffuse(data) : Diffuse.fromBLP(data);
        texture = loaded;
        textureFile = absolutePath(input);
        textured = true;
    }

    void loadM3(Bytes file, size_t section, float scale,size_t[] ids=null)
    {
        sections = sectionCount(file);
        this.section = section;
        this.scale = scale;
        sectionIds=ids.length ? ids : [section];
        auto m=sectionIds.length>1 ? readBakeMeshes(file,sectionIds,scale) : readMesh(file,sectionIds[0],scale);
        setMesh(m);
    }

    void setMesh(ref Mesh m)
    {
        positions = meshPositions(m);
        triangles = m.indices;
        uv.length = m.vertices.length;
        foreach (i, ref v; m.vertices) uv[i] = v.uv;
    }

    this(string input, bool donor, size_t section, float scale, string texturePath = null,size_t[] ids=null)
    {
        import std.math : isFinite;
        path = absolutePath(input);
        auto file = loadFile(path);
        if (!donor && path.toLower.endsWith(".m3"))
        {
            loadM3(file, section, scale,ids);
        }
        else
        {
            enforce(donor || (section == 0 && scale == 1), "A staged M2 already includes section selection and scale");
            positions = referencePositions(file);
            auto stem = stripExtension(path);
            auto skin = loadFile(sibling(stem ~ "00.skin"));
            auto remap = skinArray(skin,4,2), indices = skinArray(skin,12,2);
            enforce(indices.length && indices.length % 6 == 0, "Invalid SKIN triangles");
            triangles.length = indices.length/2;
            foreach (i, ref id; triangles)
            {
                id = number!ushort(remap, 2UL*number!ushort(indices,2*i));
                enforce(id < positions.length, "SKIN vertex exceeds M2 vertex count");
            }
            uv.length = positions.length;
            auto verts = number!uint(file,0x40);
            foreach (i, ref coords; uv) foreach (axis, ref value; coords)
            {
                value = number!float(file, verts + i*48+32+axis*4);
                enforce(value.isFinite, "Nonfinite texture coordinate");
            }
            if (donor) sockets = readWeaponSockets(file);
            if (!texturePath.length)
            {
                auto companion = sibling(stem ~ ".blp");
                if (exists(companion)) texturePath = companion;
            }
        }
        if (texturePath.length) setTexture(texturePath);
    }
}

enum landmarks = ["Hilt", "Tip", "Guard"];

class Session
{
    Weapon[2] weapons; // custom, donor
    int[3][2] picks = [[-1,-1,-1],[-1,-1,-1]];
    int active;
    bool complete, valid, flipTip, flipFace;
    string problem;


    void refresh()
    {
        valid = complete = false;
        auto source=weapons[0];
        if(source)
        {
            if(!source.originalPositions.length) source.originalPositions=source.positions;
            source.positions=source.originalPositions;
        }
        problem = null;
        if (!weapons[0] || !weapons[1]) return;
        auto ids = indices();
        complete = ids.length == 6;
        try
        {
            auto fit=weaponAlignment(source.originalPositions,weapons[1].positions,complete ? ids : null,flipTip,flipFace);
            auto aligned=new Vec3[source.originalPositions.length];
            foreach(i,p;source.originalPositions) aligned[i]=fit.position(p);
            source.positions=aligned;
            valid = true;
        }
        catch (Exception e) { problem = e.msg; }
    }

    size_t[] indices() const
    {
        size_t[] ids;
        foreach (side; picks) foreach (id; side)
            if (id >= 0) ids ~= cast(size_t)id;
        return ids;
    }

    void select(int side, int id)
    {
        picks[side][active] = id;
        refresh();
        if (picks[0][active] >= 0 && picks[1][active] >= 0 && !complete)
            foreach (j; 1 .. 4)
            {
                auto next = (active+j)%3;
                if (picks[0][next]<0 || picks[1][next]<0) { active = next; break; }
            }
    }

    string anchorArgument() const
    {
        enforce(complete && valid, "Pick three distinct, noncollinear landmarks on each weapon");
        string[] ids;
        foreach (i; indices()) ids ~= i.to!string;
        return "--anchors=" ~ ids.join(",");
    }
}
