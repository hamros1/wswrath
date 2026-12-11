module wrath;

import binaryio;
import attachments;
import mesh;
import texjpg : diffusePixels, smaller;
import std.algorithm : min, max;
import std.exception : enforce;
import std.math : sqrt, isFinite;

struct ModelFiles { ubyte[] model, skin; }

private void vector(ref ubyte[] data, size_t offset, Vec3 values)
{
    foreach (j, value; values) put(data, offset + 4*j, value);
}

private void bounds(ref ubyte[] data, size_t offset, Vec3 low, Vec3 high, float radius)
{
    vector(data, offset, low);
    vector(data, offset + 12, high);
    put(data, offset + 24, radius);
}

private void textArray(ref ubyte[] data, size_t desc, string text)
{
    auto start = arrayBlock(data, desc, text.length + 1, 1);
    data[start .. start+text.length] = cast(Bytes)text;
}

// One rigid root, one skin, one batch and one file-backed diffuse texture.
ModelFiles writeModel(Mesh mesh, string name, string texture, ushort blend, WeaponSockets sockets = WeaponSockets.init)
{
    auto m = new ubyte[304];
    m[0 .. 4] = cast(Bytes)"MD20";
    put(m, 4, 264u);
    textArray(m, 8, name);
    put(m, 0x44, 1u);
    auto seq = arrayBlock(m, 0x1c, 1, 64);
    put(m, seq+4, 1000u);
    put(m, seq+12, 0x20u); // Stand sequence stored in the model
    put(m, seq+16, ushort(32767));
    put(m, seq+60, ushort.max);
    arrayBlock(m, 0x24, 1, 2);
    auto bone = arrayBlock(m, 0x2c, 1, 88);
    put(m, bone, uint.max); // generic root
    put(m, bone+8, ushort.max);
    foreach (track; [16,36,56]) put(m, bone+track+2, ushort.max);
    auto verts = arrayBlock(m, 0x3c, mesh.vertices.length, 48);
    Vec3 low = mesh.vertices[0].position, high = low;
    float radius = 0;
    foreach (i, v; mesh.vertices)
    {
        auto at = verts + i*48;
        vector(m, at, v.position);
        m[at+12] = 255; // full weight on root bone zero
        vector(m, at+20, v.normal);
        put(m, at+32, v.uv[0]);
        put(m, at+36, v.uv[1]);
        double distance2 = 0;
        foreach (j, p; v.position)
        {
            low[j] = min(low[j], p);
            high[j] = max(high[j], p);
            distance2 += double(p)*p;
        }
        radius = max(radius, cast(float)sqrt(distance2));
    }
    enforce(radius.isFinite, "Model bounds overflow");
    bounds(m, 0xa0, low, high, radius);
    bounds(m, seq+32, low, high, radius);
    auto tex = arrayBlock(m, 0x50, 1, 16);
    textArray(m, tex+8, texture);
    // A textured batch dereferences its weight combo even for an opaque item.
    auto weight = arrayBlock(m, 0x58, 1, 20);
    put(m, weight+2, ushort.max);
    auto timeTrack = arrayBlock(m, weight+4, 1, 8);
    auto valueTrack = arrayBlock(m, weight+12, 1, 8);
    arrayBlock(m, timeTrack, 1, 4);
    auto value = arrayBlock(m, valueTrack, 1, 2);
    put(m, value, ushort(32767));
    auto material = arrayBlock(m, 0x70, 1, 4);
    put(m, material+2, blend);
    foreach (field; [0x78,0x80,0x88,0x90,0x98])
    {
        auto i = arrayBlock(m, field, 1, 2);
        if (field == 0x98) put(m, i, ushort.max);
    }

    writeSockets(m, sockets);

    auto s = new ubyte[48];
    s[0 .. 4] = cast(Bytes)"SKIN";
    put(s, 44, 256u);
    auto vi = arrayBlock(s, 4, mesh.vertices.length, 2);
    foreach (i; 0 .. mesh.vertices.length) put(s, vi+2*i, cast(ushort)i);
    auto ti = arrayBlock(s, 12, mesh.indices.length, 2);
    foreach (i, idx; mesh.indices) put(s, ti+2*i, idx);
    arrayBlock(s, 20, mesh.vertices.length, 4);
    auto section = arrayBlock(s, 28, 1, 48);
    put(s, section+6, cast(ushort)mesh.vertices.length);
    put(s, section+10, cast(ushort)mesh.indices.length);
    put(s, section+12, ushort(1));
    put(s, section+16, ushort(1));
    Vec3 center;
    foreach (i; 0 .. 3) center[i] = low[i]*0.5f + high[i]*0.5f;
    vector(s, section+20, center);
    vector(s, section+32, center);
    float sectionRadius = 0;
    foreach (v; mesh.vertices)
    {
        double d2 = 0;
        foreach (j,p; v.position) { double delta = double(p)-center[j]; d2 += delta*delta; }
        sectionRadius = max(sectionRadius, cast(float)sqrt(d2));
    }
    put(s, section+44, sectionRadius);
    auto batch = arrayBlock(s, 36, 1, 24);
    put(s, batch+8, ushort.max); // no animated color
    put(s, batch+14, ushort(1));
    return ModelFiles(m, s);
}

ubyte[] textureToBLP(Bytes file)
{
    return convertTexture(file, false);
}

// Region tiles can have non-power-of-two dimensions. Only their top level is
// used for preview and atlas assembly, before exporting a complete square atlas.
ubyte[] textureMipZero(Bytes file)
{
    return convertTexture(file, true);
}

private ubyte[] convertTexture(Bytes file, bool topOnly)
{
    enforce(file.length >= 112 && number!uint(file,0) == 0x474658 &&
            number!uint(file,4) == 3, "Expected a WildStar v3 TEX");
    uint w = number!uint(file,8), h = number!uint(file,12), levels = number!uint(file,24);
    enforce(w && h && w <= 16384 && h <= 16384 && (topOnly || (!(w & (w-1)) && !(h & (h-1)))),
            "Expected power-of-two dimensions up to 16384");
    enforce(number!uint(file,16) == 1 && number!uint(file,20) == 1, "Only 2D textures are supported");
    bool jpeg = number!uint(file,32) != 0;
    auto format = number!uint(file,28);
    bool gray = format == 6 && !jpeg;
    bool raw = format <= 1 || gray;
    enforce(raw || format == 13 || format == 14 || format == 15, "Unsupported TEX compression");
    uint maxLevels = 1;
    for (auto extent = max(w,h); extent > 1; extent >>= 1) ++maxLevels;
    enforce(levels && levels <= maxLevels && levels <= 16, "Invalid mip count");

    auto blp = new ubyte[1172];
    blp[0 .. 4] = cast(Bytes)"BLP2";
    put(blp, 4, 1u);
    blp[8] = raw ? 3 : 2;
    blp[9] = format == 13 ? 1 : (format == 14 ? 4 : 8);
    blp[10] = raw ? 2 : (format == 15 ? 7 : (format == 14 ? 1 : 0));
    // Wrath derives the mip count from the dimensions when this flag is set.
    // For a partial source pyramid, export the full-resolution image alone.
    uint outputLevels = !topOnly && levels == maxLevels ? levels : 1;
    blp[11] = outputLevels > 1;
    put(blp, 12, w);
    put(blp, 16, h);
    Bytes[16] mips;
    size_t cursor = 112;
    if (jpeg)
    {
        mips[0] = diffusePixels(file, w, h, levels);
        outputLevels = !topOnly && levels > 1 ? maxLevels : 1;
        blp[11] = outputLevels > 1;
        foreach (level; 1 .. outputLevels)
        {
            uint shift = level-1;
            mips[level] = smaller(mips[level-1], max(1u,w >> shift), max(1u,h >> shift));
        }
    }
    else foreach_reverse (level; 0 .. levels)
    {
        ulong x = max(1u, w >> level), y = max(1u, h >> level);
        ulong size = gray ? x*y : raw ? 4*x*y : ((x+3)/4)*((y+3)/4)*(format == 13 ? 8 : 16);
        mips[level] = span(file, cursor, size);
        cursor += mips[level].length;
        if (gray && level < outputLevels)
        {
            auto pixels = new ubyte[4*size];
            foreach (i, value; mips[level])
            {
                pixels[4*i .. 4*i+3] = value;
                pixels[4*i+3] = 255;
            }
            mips[level] = pixels;
        }
    }
    foreach (level; 0 .. outputLevels)
    {
        put(blp, 20+4*level, cast(uint)blp.length);
        put(blp, 84+4*level, cast(uint)mips[level].length);
        blp ~= mips[level];
    }
    return blp;
}

// Add an independently weighted emissive pass to a freshly generated rigid M2.
void addGlow(ref ModelFiles files, string texture)
{
    ref m() { return files.model; }
    ref s() { return files.skin; }
    size_t appendSecond(ref ubyte[] bytes, uint desc, uint stride)
    {
        enforce(number!uint(bytes,desc)==1,"Expected a single-layer equipment model");
        auto old = number!uint(bytes,desc+4);
        auto start = arrayBlock(bytes,desc,2,stride);
        bytes[start..start+stride] = bytes[old..old+stride];
        return start+stride;
    }
    auto tex = appendSecond(m(),0x50,16);
    textArray(m(),tex+8,texture);
    auto material = appendSecond(m(),0x70,4);
    put(m(),material,ushort(17)); // unlit, depth writes disabled
    put(m(),material+2,ushort(4)); // additive
    put(m(),appendSecond(m(),0x80,2),ushort(1));
    put(m(),appendSecond(m(),0x90,2),ushort(1));
    auto batch = appendSecond(s(),36,24);
    s()[batch..batch+24] = s()[batch-24..batch];
    foreach (off; [10,12,16,20]) put(s(),batch+off,ushort(1));
    auto cycle = arrayBlock(m(),0x14,1,4);
    import materials : glowPeriodMs;
    put(m(),cycle,glowPeriodMs);
    auto weight = appendSecond(m(),0x58,20);
    put(m(),weight,ushort(1)); // linear interpolation on global sequence zero
    auto times = arrayBlock(m(),weight+4,1,8);
    auto values = arrayBlock(m(),weight+12,1,8);
    auto t = arrayBlock(m(),times,3,4);
    auto v = arrayBlock(m(),values,3,2);
    foreach (i,val; [8192,24575,8192])
    {
        put(m(),t+4*i,cast(uint)(glowPeriodMs*i/2));
        put(m(),v+2*i,cast(ushort)val);
    }
}
