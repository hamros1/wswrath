module mesh;

import binaryio;
import std.exception : enforce;
import std.math : ldexp, sqrt, isFinite;

alias Vec3 = float[3];
struct Vertex { Vec3 position; Vec3 normal; float[2] uv; }
struct Mesh { Vertex[] vertices; ushort[] indices; }

private float half(ushort bits)
{
    int exp = (bits >> 10) & 31;
    enforce(exp != 31, "Nonfinite texture coordinate");
    auto mantissa = bits & 1023;
    auto magnitude = ldexp(cast(float)(exp ? 1024 + mantissa : mantissa), exp ? exp - 25 : -24);
    return cast(float)((bits & 0x8000) ? -magnitude : magnitude);
}

// M3 pointers count elements and use offsets relative to the end of the
// enclosing struct array, including its 16-byte padding.
private Bytes block(Bytes file, size_t pointer, size_t base, uint stride)
{
    auto count = number!ulong(file, pointer);
    auto off = number!ulong(file, pointer + 8);
    auto tail = span(file, base, file.length - base);
    enforce(off <= tail.length && count <= (tail.length - off) / stride, "Invalid M3 array");
    return span(tail, off, count * stride);
}

private struct Geometry
{
    Bytes header, vertices, indices, sections;
}

private Geometry geometry(Bytes file)
{
    enforce(span(file, 0, 4) == cast(Bytes)"LDOM" && number!uint(file, 4) == 100,
            "Expected a WildStar v100 M3");
    enforce(file.length >= 0x630 && number!ulong(file, 0x250) == 1, "Expected one M3 geometry block");
    auto h = block(file, 0x250, 0x630, 0xc8);
    size_t base = cast(size_t)(h.ptr - file.ptr) + 0xd0;
    enforce(base <= file.length, "Truncated M3 geometry");
    auto tail = file[base .. $];
    Geometry g;
    g.header = h;
    // The pointer descriptors are in the header, their payloads in tail.
    Bytes payload(size_t field, uint width)
    {
        auto n = number!ulong(h, field);
        auto off = number!ulong(h, field + 8);
        enforce(off <= tail.length && n <= (tail.length - off) / width, "Invalid M3 geometry stream");
        return span(tail, off, n * width);
    }
    g.vertices = payload(0x38, 1);
    g.indices = payload(0x70, 1);
    g.sections = payload(0x80, 112);
    return g;
}

size_t sectionCount(Bytes file)
{
    return geometry(file).sections.length / 112;
}

void describeMesh(Bytes file)
{
    import std.stdio : writefln;
    auto g = geometry(file);
    foreach (i; 0 .. g.sections.length / 112)
    {
        auto row = g.sections[i * 112 .. $];
        writefln("mesh %s  vertices %s  indices %s  material %s", i,
            number!uint(row, 12), number!uint(row, 8), row[0x16]);
    }
    foreach (i, path; texturePaths(file)) writefln("texture %s  %s", i, path);
}

string[] texturePaths(Bytes file)
{
    string[] paths;
    auto textures = block(file, 0x1c0, 0x630, 32);
    auto strings = cast(size_t)(textures.ptr - file.ptr) + textures.length;
    foreach (i; 0 .. textures.length / 32)
    {
        import std.conv : to;
        auto at = cast(size_t)(textures.ptr - file.ptr) + 32*i + 16;
        auto bytes = block(file, at, strings, 2);
        wstring path;
        for (size_t j = 0; j < bytes.length; j += 2)
        {
            auto ch = number!ushort(bytes,j);
            if (!ch) break;
            path ~= cast(wchar)ch;
        }
        paths ~= path.to!string;
    }
    return paths;
}

Mesh readMesh(Bytes file, size_t section, float scale)
{
    enforce(scale.isFinite && scale > 0, "Scale must be finite and positive");
    auto g = geometry(file);
    auto h = g.header;
    enforce(section < g.sections.length / 112, "Mesh selection out of range");
    auto row = g.sections[section * 112 .. $];
    uint firstIndex = number!uint(row, 0), firstVertex = number!uint(row, 4);
    uint ni = number!uint(row, 8), nv = number!uint(row, 12);
    enforce(nv > 0 && nv <= ushort.max && ni > 0 && ni <= ushort.max && ni % 3 == 0,
            "Mesh must fit one Wrath triangle section");
    enforce(h[0x6c] == 2, "Only 16-bit local M3 indices are supported");
    ushort stride = number!ushort(h, 0x1c), flags = number!ushort(h, 0x1e);
    ubyte pos = h[0x2b], uv = h[0x33], kind = h[0x20];
    enforce((flags & 0x101) == 0x101 && (kind == 1 || kind == 2) && h[0x28] == 5,
            "Mesh needs float or packed positions and half-float UV0");
    enforce(pos + (kind == 1 ? 12 : 6) <= stride && uv + 4 <= stride, "Invalid vertex stride");
    enforce(ulong(firstVertex) + nv <= number!uint(h, 0x18) &&
            ulong(firstIndex) + ni <= number!uint(h, 0x68), "Invalid M3 section range");
    auto verts = span(g.vertices, ulong(firstVertex) * stride, ulong(nv) * stride);
    auto indices = span(g.indices, ulong(firstIndex) * 2, ulong(ni) * 2);

    Mesh m;
    m.vertices.length = nv;
    foreach (i, ref v; m.vertices)
    {
        auto data = verts[i * stride .. $];
        float[3] p;
        foreach (j; 0 .. 3)
        {
            float x = kind == 1 ? number!float(data, pos + j * 4) :
                                  number!short(data, pos + j * 2) / 1024.0f;
            p[j] = x * scale;
            enforce(p[j].isFinite, "Nonfinite vertex position");
        }
        // Rotate the Y-up source to Z-up while preserving handedness.
        v.position = [p[0], -p[2], p[1]];
        v.normal[] = 0;
        v.uv = [half(number!ushort(data, uv)), half(number!ushort(data, uv + 2))];
    }
    m.indices.length = ni;
    foreach (i, ref idx; m.indices)
    {
        idx = number!ushort(indices, i * 2);
        enforce(idx < nv, "Index outside selected mesh");
    }
    foreach (face; 0 .. ni / 3)
    {
        auto ids = m.indices[3 * face .. 3 * face + 3];
        auto a = m.vertices[ids[0]].position, b = m.vertices[ids[1]].position, c = m.vertices[ids[2]].position;
        foreach (axis; 0 .. 3)
        {
            auto j = (axis + 1) % 3, k = (axis + 2) % 3;
            auto n = (b[j]-a[j])*(c[k]-a[k]) - (b[k]-a[k])*(c[j]-a[j]);
            foreach (id; ids) m.vertices[id].normal[axis] += n;
        }
    }
    foreach (ref v; m.vertices)
    {
        auto n = v.normal;
        auto length = sqrt(n[0]*n[0] + n[1]*n[1] + n[2]*n[2]);
        enforce(length.isFinite, "Normal overflow (reduce scale)");
        if (length > 0) v.normal[] /= length;
        else v.normal = [0f,0f,1f];
    }
    return m;
}
