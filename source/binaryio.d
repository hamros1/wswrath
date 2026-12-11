module binaryio;

import std.exception : enforce;
import std.bitmanip : littleEndianToNative, nativeToLittleEndian;

alias Bytes = const(ubyte)[];

Bytes span(Bytes data, ulong offset, ulong size)
{
    enforce(offset <= data.length && size <= data.length - offset, "Truncated or invalid binary range");
    return data[cast(size_t)offset .. cast(size_t)(offset + size)];
}

T number(T)(Bytes data, ulong offset)
{
    return littleEndianToNative!T(span(data, offset, T.sizeof)[0 .. T.sizeof]);
}

void put(T)(ref ubyte[] data, size_t offset, T value)
{
    enforce(offset <= data.length && T.sizeof <= data.length - offset, "Invalid writer offset");
    data[offset .. offset + T.sizeof] = nativeToLittleEndian(value)[];
}

// Describe an aligned M2 / SKIN array and return the position of its payload.
size_t arrayBlock(ref ubyte[] data, size_t header, size_t count, size_t stride)
{
    auto start = (data.length + 15) & ~size_t(15);
    enforce(count <= uint.max && start <= uint.max && stride > 0 &&
            count <= (uint.max - start) / stride, "Output exceeds format limits");
    data.length = start + count * stride;
    put(data, header, cast(uint)count);
    put(data, header + 4, cast(uint)start);
    return start;
}
