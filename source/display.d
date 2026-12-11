module display;

import binaryio;
import std.exception : enforce;

// Clone the active client's equipment display, including its icon and effects.
// Keep the full string table so every existing row retains its string offsets.
ubyte[] addDisplay(Bytes file, uint donor, uint id, string model, string iconName = "", string secondModel = "")
{
    enum width = 25 * 4;
    enforce(span(file, 0, 4) == cast(Bytes)"WDBC" && number!uint(file,8) == 25 &&
            number!uint(file,12) == width, "Expected build 12340 ItemDisplayInfo.dbc");
    enforce(id != 0, "Display ID must be positive");
    auto count = number!uint(file,4);
    auto strings = number!uint(file,16);
    ulong stringAt = 20 + ulong(count)*width;
    enforce(stringAt + strings == file.length && strings > 0 && file[cast(size_t)stringAt] == 0 &&
            file[$-1] == 0, "Invalid DBC string block");
    Bytes source;
    foreach (i; 0 .. count)
    {
        auto record = span(file, 20 + ulong(i)*width, width);
        auto current = number!uint(record,0);
        enforce(current != id, "Display ID already exists");
        if (current == donor) source = record;
    }
    enforce(source.length != 0, "Donor display ID not found");
    auto row = source.dup;
    put(row, 0, id);
    put(row, 4, strings);
    foreach (offset; [8,12,16]) put(row, offset, 0u);
    auto newStrings = model ~ ".mdx\0";
    if (secondModel.length)
    {
        put(row, 8, strings + cast(uint)newStrings.length);
        newStrings ~= secondModel ~ ".mdx\0";
    }
    if (iconName.length)
    {
        put(row, 20, strings + cast(uint)newStrings.length); // InventoryIcon[0]
        newStrings ~= iconName ~ '\0';
    }
    auto result = file[0 .. cast(size_t)stringAt].dup;
    result ~= row;
    result ~= file[cast(size_t)stringAt .. $];
    result ~= cast(Bytes)newStrings;
    put(result, 4, count+1);
    put(result, 16, cast(uint)(result.length-stringAt-width));
    return result;
}
