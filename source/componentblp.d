// Character composites in build 12340 read palette indices and a separate alpha plane.
module componentblp;

import binaryio;
import diffuse : Diffuse, rawBLP;
import std.algorithm : max, min, sort;
import std.exception : enforce;

private struct Swatch
{
    uint color, weight;
}

private struct ColorBox
{
    Swatch[] colors;
    uint channel;
    ulong weight, priority;

    this(Swatch[] entries)
    {
        colors = entries;
        uint[3] low = [255, 255, 255], high;
        foreach (entry; entries)
        {
            weight += entry.weight;
            foreach (c; 0 .. 3)
            {
                auto value = (entry.color >> (8*c)) & 255;
                low[c] = min(low[c], value);
                high[c] = max(high[c], value);
            }
        }
        foreach (c; 0 .. 3u)
        {
            auto score = (high[c] - low[c]) * weight;
            if (score > priority) { channel = c; priority = score; }
        }
    }
}

// Use a shared, coverage-weighted median-cut palette for every mip.
ubyte[] componentBLP(Bytes raw)
{
    enforce(raw.length >= 1172 && raw[8] == 3, "Expected a BGRA component bake");
    uint[uint] weights;
    for (size_t i = 1172; i < raw.length; i += 4)
    {
        if (raw[i+3]) weights[number!uint(raw,i) & 0xFFFFFF] += raw[i+3];
    }
    Swatch[] colors;
    foreach (color, count; weights) colors ~= Swatch(color,count);
    auto output = raw[0 .. 1172].dup;
    output[8 .. 11] = [1, 8, 0];
    ubyte[uint] indices;
    if (colors.length)
    {
        colors.sort!((a,b) => a.color < b.color);
        ColorBox[] boxes = [ColorBox(colors)];
        while (boxes.length < 256)
        {
            size_t selected;
            foreach (i; 1 .. boxes.length)
                if (boxes[i].priority > boxes[selected].priority) selected = i;
            auto box = boxes[selected];
            if (!box.priority) break;
            auto shift = 8 * box.channel;
            box.colors.sort!((a,b) {
                auto x = (a.color >> shift) & 255, y = (b.color >> shift) & 255;
                return x == y ? a.color < b.color : x < y;
            });
            size_t mid;
            ulong sum;
            do { sum += box.colors[mid++].weight; }
            while (2*sum < box.weight && mid+1 < box.colors.length);
            boxes[selected] = ColorBox(box.colors[0 .. mid]);
            boxes ~= ColorBox(box.colors[mid .. $]);
        }
        foreach (i, box; boxes)
        {
            ulong[3] sum;
            foreach (entry; box.colors)
            {
                indices[entry.color] = cast(ubyte)i;
                foreach (c; 0 .. 3)
                    sum[c] += ulong((entry.color >> (8*c)) & 255) * entry.weight;
            }
            foreach (c; 0 .. 3) output[148+4*i+c] = cast(ubyte)((sum[c]+box.weight/2)/box.weight);
        }
    }
    foreach (level; 0 .. 16)
    {
        uint offset = number!uint(raw,20+4*level), size = number!uint(raw,84+4*level);
        if (!offset) break;
        auto mip = span(raw,offset,size);
        size_t start = output.length, count = size/4;
        put(output,20+4*level,cast(uint)start);
        put(output,84+4*level,cast(uint)(2*count));
        output.length += 2*count;
        foreach (i; 0 .. count)
        {
            auto alpha = mip[4*i+3];
            if (alpha) output[start+i] = indices[number!uint(mip,4*i) & 0xFFFFFF];
            output[start+count+i] = alpha;
        }
    }
    return output;
}

// Prepared artwork is already laid out in the UV space of a single region.
ubyte[] preparedComponent(Diffuse art, uint width, uint height)
{
    auto pixels = new ubyte[4*width*height];
    foreach (y; 0 .. height) foreach (x; 0 .. width)
    {
        size_t i = 4*(y*width+x);
        pixels[i .. i+4] = art.sample((x+0.5)/width,(y+0.5)/height)[];
    }
    return componentBLP(rawBLP(width,height,pixels));
}
