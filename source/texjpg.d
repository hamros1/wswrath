module texjpg;

import binaryio, jpegtables;
import std.algorithm : clamp, min;
import std.exception : enforce;
import std.math : cos, PI, sqrt, round;

// TEX stores an MSB-first entropy stream with implicit default Huffman tables.
private struct Bits
{
    Bytes data;
    size_t cursor;
    int take(int n)
    {
        enforce(cursor + n <= data.length*8, "Truncated TEX entropy stream");
        int value;
        foreach (i; 0 .. n)
        {
            value = (value << 1) | ((data[cursor/8] >> (7-cursor%8)) & 1);
            ++cursor;
        }
        return value;
    }
    int amplitude(int n)
    {
        if (!n) return 0;
        int raw = take(n);
        return raw < (1 << (n-1)) ? raw - (1 << n) + 1 : raw;
    }
    int symbol(Bytes table)
    {
        int first, value, offset = 16;
        foreach (i; 0 .. 16)
        {
            value = (value << 1) + take(1);
            int count = table[i];
            if (value < first + count) return table[offset + value-first];
            first = (first+count) << 1;
            offset += count;
        }
        throw new Exception("Invalid TEX Huffman code");
    }
}

private immutable ubyte[64] scan = [
     0, 1, 8,16, 9, 2, 3,10,17,24,32,25,18,11, 4, 5,
    12,19,26,33,40,48,41,34,27,20,13, 6, 7,14,21,28,
    35,42,49,56,57,50,43,36,29,22,15,23,30,37,44,51,
    58,59,52,45,38,31,39,46,53,60,61,54,47,55,62,63
];

private double[8][8] cosineBasis()
{
    double[8][8] basis;
    foreach (x; 0 .. 8)
        foreach (k; 0 .. 8)
            basis[x][k] = 0.5 * (k ? 1 : 1/sqrt(2.0)) * cos((2*x+1)*k*PI/16);
    return basis;
}
private immutable basis = cosineBasis();

private struct Channel
{
    int previousDC;
    int constant = -1;
    bool chroma;
    float[64] quant;

    void decode(ref Bits bits, ref int[64] pixels)
    {
        if (constant >= 0) { pixels[] = constant; return; }
        int delta = bits.amplitude(bits.symbol(chroma ? chromaDC[] : lumaDC[]));
        previousDC += delta;
        enforce(previousDC >= -32768 && previousDC <= 32767, "Out-of-range TEX DC");
        double[64] coeff = 0;
        coeff[0] = cast(int)(previousDC * quant[0]);
        for (int n = 1; n < 64;)
        {
            int symbol = bits.symbol(chroma ? chromaAC[] : lumaAC[]);
            if (!symbol) break;
            if (symbol == 0xf0)
            {
                n += 16;
                enforce(n <= 64, "Invalid zero run");
                continue;
            }
            n += symbol >> 4;
            enforce(n < 64, "Invalid coefficient run");
            int index = scan[n++];
            coeff[index] = cast(int)(bits.amplitude(symbol & 15) * quant[index]);
        }
        double[64] tmp;
        foreach (y; 0 .. 8)
            foreach (x; 0 .. 8)
            {
                double sum = 0;
                foreach (k; 0 .. 8) sum += coeff[y*8+k] * basis[x][k];
                tmp[y*8+x] = sum;
            }
        foreach (y; 0 .. 8)
            foreach (x; 0 .. 8)
            {
                double sum = 0;
                foreach (k; 0 .. 8) sum += tmp[k*8+x]*basis[y][k];
                int v = cast(int)round(sum);
                pixels[y*8+x] = chroma ? clamp(v,-256,255) : clamp(v+128,0,255);
            }
    }
}

private ubyte byteColor(int value) { return cast(ubyte)clamp(value,0,255); }

// Decode the largest mip. Callers regenerate the mip chain uniformly, including
// the small levels where the source uses codec-specific block padding.
ubyte[] diffusePixels(Bytes file, uint width, uint height, uint levels)
{
    uint type = number!uint(file,36);
    enforce(type <= 2 && number!uint(file,28) == 0, "Unknown JPEG-family TEX mode");
    enforce(width <= 4096 && height <= 4096 && levels <= 13 &&
            number!uint(file,52) >= levels, "Unsupported JPEG-family dimensions or mip table");
    ulong offset = 112;
    foreach (i; 0 .. levels-1) offset += number!uint(file,56+4*i);
    Bits bits = Bits(span(file, offset, number!uint(file,56+4*(levels-1))));
    Channel[4] channels;
    foreach (i, ref c; channels)
    {
        auto props = file[40+3*i .. 43+3*i];
        enforce(props[0] <= 100, "Invalid TEX channel quality");
        c.chroma = type != 1 && (i == 1 || i == 2);
        if (props[1]) c.constant = props[2];
        foreach (j; 0 .. 64)
        {
            float q = c.chroma ? chromaQuant[j] : lumaQuant[j];
            c.quant[j] = clamp(q*((100-props[0])*0.02f),1f,255f);
        }
    }
    uint side = type == 0 ? 16 : 8;
    auto bgra = new ubyte[width*height*4];
    for (uint top = 0; top < height; top += side)
        for (uint left = 0; left < width; left += side)
        {
            int[64][4][4] blocks;
            foreach (i, ref c; channels)
            {
                uint count = side == 16 && !c.chroma ? 4 : 1;
                foreach (b; 0 .. count) c.decode(bits,blocks[i][b]);
            }
            foreach (y; 0 .. min(side,height-top))
                foreach (x; 0 .. min(side,width-left))
                {
                    int[4] p;
                    foreach (i, ref c; channels)
                    {
                        bool subsampled = side == 16 && c.chroma;
                        uint ix = subsampled ? x/2 : x, iy = subsampled ? y/2 : y;
                        p[i] = blocks[i][(iy/8)*2+ix/8][(iy%8)*8+ix%8];
                    }
                    int r, g, b, a;
                    if (type == 1)
                    {
                        a=p[0]; r=p[1]; g=p[2]; b=p[3];
                    }
                    else
                    {
                        int t = p[0] - (p[2] >> 1);
                        g = t + p[2];
                        b = clamp(t - (p[1] >> 1),0,255);
                        r = b + p[1];
                        a = p[3];
                    }
                    auto dst = 4*((top+y)*width+left+x);
                    bgra[dst] = byteColor(b);
                    bgra[dst+1] = byteColor(g);
                    bgra[dst+2] = byteColor(r);
                    bgra[dst+3] = byteColor(a);
                }
        }
    return bgra;
}

ubyte[] smaller(Bytes pixels, uint w, uint h)
{
    import std.algorithm : max;
    uint nw = max(1u,w/2), nh = max(1u,h/2);
    auto result = new ubyte[nw*nh*4];
    foreach (y; 0 .. nh)
        foreach (x; 0 .. nw)
            foreach (c; 0 .. 4u)
            {
                uint sum;
                foreach (dy; 0 .. 2u)
                    foreach (dx; 0 .. 2u)
                        sum += pixels[4*(min(2*y+dy,h-1)*w+min(2*x+dx,w-1))+c];
                result[4*(y*nw+x)+c] = cast(ubyte)((sum+2)/4);
            }
    return result;
}
