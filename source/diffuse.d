module diffuse;

import binaryio;
import std.math : floor;
import wrath : textureMipZero;

// Sample mip zero of a BLP created by textureToBLP, including BC1/2/3.
alias Pixel = ubyte[4]; // BGRA
struct Diffuse
{
    private Bytes data, palette;
    private uint alphaBits;
    private uint width, height, blockSize, encoding;
    private bool raw;

    this(Bytes tex)
    {
        this = fromBLP(textureMipZero(tex));
    }

    static Diffuse fromBLP(Bytes blp)
    {
        import std.exception : enforce;
        enforce(blp.length >= 148 && blp[0 .. 4] == cast(Bytes)"BLP2", "Expected a BLP2 texture");
        Diffuse result;
        result.width = number!uint(blp, 12);
        result.height = number!uint(blp, 16);
        result.raw = blp[8] == 3;
        if (blp[8] == 1)
        {
            result.palette = span(blp,148,1024);
            result.alphaBits = blp[9];
            enforce(result.alphaBits == 0 || result.alphaBits == 1 || result.alphaBits == 4 || result.alphaBits == 8,
                    "Invalid component palette alpha depth");
        }
        result.encoding = blp[10];
        result.blockSize = result.encoding == 0 ? 8 : 16;
        result.data = span(blp, number!uint(blp, 20), number!uint(blp, 84));
        enforce(result.width && result.height && result.width <= 16384 && result.height <= 16384,
                "Invalid BLP dimensions");
        enforce(result.raw || result.palette.length || (blp[8] == 2 && (result.encoding == 0 || result.encoding == 1 || result.encoding == 7)),
                "Viewer supports indexed, BGRA and BC1/2/3 BLP2 textures");
        ulong bytes = result.raw ? 4UL*result.width*result.height :
            ulong((result.width+3)/4)*((result.height+3)/4)*result.blockSize;
        if (result.palette.length)
        {
            ulong count = ulong(result.width)*result.height;
            bytes = count + (count*result.alphaBits+7)/8;
        }
        enforce(result.data.length == bytes, "Invalid BLP top mip size");
        return result;
    }

    @property bool loaded() const { return data.length != 0; }
    @property uint rows() const { return height; }
    @property uint columns() const { return width; }

    Pixel sample(double u, double v) const
    {
        uint x = cast(uint)((u - floor(u)) * width) % width;
        uint y = cast(uint)((v - floor(v)) * height) % height;
        if (palette.length)
        {
            auto i = size_t(y)*width+x;
            auto at = 4*data[i];
            Pixel pixel = palette[at .. at+4][0 .. 4];
            pixel[3] = 255;
            if (alphaBits)
            {
                uint mask = (1u << alphaBits)-1;
                auto bit = i*alphaBits;
                auto value = (data[size_t(width)*height+bit/8] >> (bit%8)) & mask;
                pixel[3] = cast(ubyte)(value*255/mask);
            }
            return pixel;
        }
        if (raw)
        {
            size_t i = 4 * (size_t(y) * width + x);
            return data[i .. i + 4][0 .. 4];
        }
        auto b = data[((y / 4) * ((width + 3) / 4) + x / 4) * blockSize .. $];
        uint p = (y % 4) * 4 + x % 4;
        auto c = b[blockSize - 8 .. $];
        uint c0 = number!ushort(c, 0), c1 = number!ushort(c, 2);
        uint code = (number!uint(c, 4) >> (2 * p)) & 3;
        bool shortTable = blockSize == 8 && c0 <= c1;
        Pixel result;
        foreach (j; 0 .. 3)
        {
            uint shift = [0, 5, 11][j], mask = j == 1 ? 63 : 31;
            uint a = (c0 >> shift) & mask, d = (c1 >> shift) & mask;
            a = (a * 255 + mask / 2) / mask;
            d = (d * 255 + mask / 2) / mask;
            uint value;
            final switch (code)
            {
            case 0: value = a; break;
            case 1: value = d; break;
            case 2: value = shortTable ? (a + d) / 2 : (2 * a + d) / 3; break;
            case 3: value = shortTable ? 0 : (a + 2 * d) / 3; break;
            }
            result[j] = cast(ubyte)value;
        }
        result[3] = 255;
        if (blockSize == 8 && shortTable && code == 3) result[3] = 0;
        if (encoding == 1) result[3] = cast(ubyte)(((b[p / 2] >> (4 * (p % 2))) & 15) * 17);
        if (encoding == 7)
        {
            auto alpha = (number!ulong(b, 0) >> (16 + 3 * p)) & 7;
            uint a = b[0], d = b[1];
            if (alpha < 2) result[3] = b[cast(size_t)alpha];
            else if (a > d) result[3] = cast(ubyte)(((8 - alpha) * a + (alpha - 1) * d) / 7);
            else if (alpha < 6) result[3] = cast(ubyte)(((6 - alpha) * a + (alpha - 1) * d) / 5);
            else result[3] = alpha == 7 ? 255 : 0;
        }
        return result;
    }
}

ubyte[] rawBLP(uint width, uint height, Bytes pixels)
{
    import std.algorithm : max;
    import std.exception : enforce;
    import texjpg : smaller;

    enforce(width && height && width <= 16384 && height <= 16384 &&
            !(width & (width - 1)) && !(height & (height - 1)), "Expected power-of-two BLP dimensions");
    enforce(pixels.length == 4UL * width * height, "Invalid BGRA pixel count");
    auto blp = new ubyte[1172];
    blp[0 .. 4] = cast(Bytes)"BLP2";
    put(blp, 4, 1u);
    blp[8 .. 12] = [3, 8, 2, cast(ubyte)(width > 1 || height > 1)];
    put(blp, 12, width);
    put(blp, 16, height);
    for (uint level = 0; ; ++level)
    {
        put(blp, 20 + 4*level, cast(uint)blp.length);
        put(blp, 84 + 4*level, cast(uint)pixels.length);
        blp ~= pixels;
        if (width == 1 && height == 1) break;
        pixels = smaller(pixels, width, height);
        width = max(1u, width / 2);
        height = max(1u, height / 2);
    }
    return blp;
}
