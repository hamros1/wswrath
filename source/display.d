module display;

import binaryio;
import std.exception : enforce;

// Clone a display, changing only the specified string fields (empty clears one).
ubyte[] cloneDisplay(Bytes file, uint donor, uint id, string[uint] fields)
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
    string newStrings;
    foreach (field; 1u .. 25u)
    {
        if (auto value = field in fields)
        {
            put(row, 4 * field, value.length ? strings + cast(uint)newStrings.length : 0u);
            if (value.length) newStrings ~= *value ~ '\0';
        }
    }
    auto result = file[0 .. cast(size_t)stringAt].dup;
    result ~= row;
    result ~= file[cast(size_t)stringAt .. $];
    result ~= cast(Bytes)newStrings;
    put(result, 4, count+1);
    put(result, 16, cast(uint)(result.length-stringAt-width));
    return result;
}

ubyte[] addDisplay(Bytes file, uint donor, uint id, string model, string iconName = "", string secondModel = "")
{
    string[uint] fields = [1u: model ~ ".mdx", 2u: secondModel.length ? secondModel ~ ".mdx" : "",
                           3u: "", 4u: ""];
    if (iconName.length) fields[5] = iconName;
    return cloneDisplay(file, donor, id, fields);
}
