// WildStar armor textures composed for the item browser and the Wrath exporter.
module materials;

import binaryio, diffuse;
import std.algorithm : clamp, max;
import std.exception : enforce;
import std.math : abs;

ubyte[] colorTex(uint width, uint height)
{
    enforce(width && height && width <= 4096 && height <= 4096, "Invalid material dimensions");
    auto tex = new ubyte[112 + 4*width*height];
    put(tex, 0, 0x474658u);
    put(tex, 4, 3u);
    put(tex, 8, width);
    put(tex, 12, height);
    foreach (at; [16,20,24]) put(tex, at, 1u);
    return tex;
}

// One byte encodes three bands of 85 shade indices. Row zero of the ramp is padding.
// A zero entry in rows preserves that channel's original painted color.
ubyte[] dyeTexture(Diffuse base, Diffuse mask, Diffuse ramp, uint[3] rows)
{
    enforce(base.loaded && mask.loaded && ramp.columns == 85, "Missing armor dye inputs");
    Pixel[255] colors;
    foreach (i; 0 .. colors.length)
    {
        auto row = rows[i/85];
        enforce(row < ramp.rows, "Invalid dye ramp row");
        if (row) colors[i] = ramp.sample((i%85+0.5)/85, (row+0.5)/ramp.rows);
    }
    auto tex = colorTex(base.columns, base.rows);
    foreach (y; 0 .. base.rows) foreach (x; 0 .. base.columns)
    {
        auto u = (x+0.5)/base.columns, v = (y+0.5)/base.rows;
        auto p = base.sample(u,v), m = mask.sample(u,v);
        auto index = m[0];
        if (m[3] && index < 255 && rows[index/85]) p[0..3] = colors[index][0..3];
        auto at = 112 + 4*(y*base.columns+x);
        tex[at..at+4] = p[];
    }
    return tex;
}

// Approximate a masked SkinFX gradient with an emissive image and a looping opacity.
ubyte[] glowTexture(Diffuse mask, Diffuse gradient)
{
    auto tex = colorTex(mask.columns, mask.rows);
    foreach (y; 0 .. mask.rows) foreach (x; 0 .. mask.columns)
    {
        auto m = mask.sample((x+0.5)/mask.columns,(y+0.5)/mask.rows);
        uint intensity = max(m[0],m[1],m[2]);
        auto p = gradient.sample((intensity+0.5)/256,0.5);
        auto at = 112 + 4*(y*mask.columns+x);
        foreach (c; 0..3) tex[at+c] = cast(ubyte)(p[c]*intensity/255);
        tex[at+3] = 255;
    }
    return tex;
}

enum glowPeriodMs = 2400u;
double glowOpacity(double seconds)
{
    auto phase = (seconds * 1000 % glowPeriodMs) / glowPeriodMs;
    return 0.25 + 0.5*(1 - abs(phase*2-1));
}

// Fixed-light approximation for clients that only consume the painted diffuse.
ubyte[] bakeNormalDetail(Diffuse base, Diffuse normal)
{
    import std.math : sqrt;
    enforce(base.loaded && normal.loaded,"Missing texture for normal detail bake");
    auto tex=colorTex(base.columns,base.rows);
    foreach(y;0..base.rows) foreach(x;0..base.columns)
    {
        auto u=(x+0.5)/base.columns, v=(y+0.5)/base.rows;
        auto p=base.sample(u,v), n=normal.sample(u,v);
        if(n != [0,0,0,0])
        {
            double nx=(n[2]-127.5)/127.5, ny=(n[3]-127.5)/127.5;
            double nz=sqrt(max(0.0,1-nx*nx-ny*ny));
            double factor=clamp(0.5+0.5*nz-0.25*nx-0.25*ny,0.5,1.25);
            foreach(c;0..3) p[c]=cast(ubyte)clamp(p[c]*factor+0.5,0,255);
        }
        auto at=112+4*(y*base.columns+x);
        tex[at..at+4]=p[];
    }
    return tex;
}
