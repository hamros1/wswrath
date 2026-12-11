module itemcatalog;

import binaryio, vault;
import std.algorithm : canFind, endsWith, sort, startsWith;
import std.conv : to;
import std.exception : enforce;
import std.file : exists;
import std.path : buildPath, stripExtension;
import std.string : replace, toLower, split;
import std.utf : toUTF8;

private string wideString(Bytes data, ulong offset)
{
    enforce(offset <= data.length, "Invalid client string offset");
    auto start = cast(size_t)offset;
    for (size_t end = start; end + 1 < data.length; end += 2)
        if (!data[end] && !data[end + 1])
            return (cast(const(wchar)[])data[start .. end]).toUTF8;
    throw new Exception("Unterminated client table string");
}

private struct Table
{
    Bytes rows;
    size_t count, stride;
    private size_t[string] offsets;
    this(Bytes data)
    {
        enforce(span(data, 0, 4) == cast(Bytes)"LBTD", "Expected a WildStar DTBL");
        auto header = span(data, 96, data.length - 96);
        stride = number!ulong(data, 24);
        auto fields = number!ulong(data, 32);
        auto desc = number!ulong(data, 40);
        count = number!ulong(data, 48);
        enforce(fields <= data.length / 24, "Invalid DTBL column count");
        auto columns = span(header, desc, fields * 24);
        auto names = (desc + columns.length + 15) & ~15UL;
        auto at = number!ulong(data, 64);
        rows = span(header, at, header.length - at);
        enforce(stride && count <= rows.length / stride, "Invalid DTBL row span");
        size_t offset;
        foreach (i; 0 .. fields)
        {
            auto row = columns[i*24 .. $];
            auto off = number!ulong(row, 8);
            enforce(names <= header.length && off <= header.length - names, "Invalid DTBL field name");
            auto name = wideString(header, names + off);
            auto type = number!ushort(row, 16);
            enforce(type == 3 || type == 4 || type == 130, "Unsupported item table column");
            if (type == 130) offset = (offset + 7) & ~size_t(7);
            offsets[name] = offset;
            offset += type == 130 ? 8 : 4;
        }
        enforce(offset <= stride, "Invalid DTBL stride");
    }

    private size_t field(size_t i, string name)
    {
        auto off = name in offsets;
        enforce(off !is null && i < count, "Missing item table field " ~ name);
        return stride * i + *off;
    }
    uint value(size_t i, string name) { return number!uint(rows, field(i, name)); }
    string str(size_t i, string name) { return wideString(rows, number!ulong(rows, field(i, name))); }
}

private struct Language
{
    Bytes strings;
    uint[uint] offsets;
    this(Bytes data)
    {
        enforce(span(data, 0, 4) == cast(Bytes)"XETL", "Expected a WildStar language file");
        auto payload = span(data, 96, data.length - 96);
        auto n = number!ulong(data, 64);
        enforce(n <= payload.length / 8, "Invalid language table count");
        auto ids = span(payload, number!ulong(data, 72), n * 8);
        auto at = number!ulong(data, 88);
        strings = span(payload, at, payload.length - at);
        foreach (i; 0 .. n) offsets[number!uint(ids, i*8)] = number!uint(ids, i*8+4);
    }
    string lookup(uint id)
    {
        auto off = id in offsets;
        return off ? wideString(strings, 2UL * *off) : "";
    }
}

struct SourceModel { string path, color; }
struct ItemAppearance { string description; SourceModel[] models; }
struct SourceItem
{
    uint id, display;
    string name, type, search, idText;
}

private string key(string path) { return path.replace("\\", "/").toLower; }

class WildStarItems
{
    string archive;
    SourceItem[] items;
    ItemAppearance[uint] appearances;
    private Entry[string] files;
    private string[][string] variants;
    bool english;

    this(string patch)
    {
        archive = buildPath(patch, "ClientData.archive");
        auto index = new Catalog(buildPath(patch, "ClientData.index"));
        index.walk((e) {
            auto path = key(e.path);
            if (path.endsWith(".m3", ".tex") || path.startsWith("db/item"))
                files[path] = e;
            if (path.endsWith(".m3"))
            {
                auto stem = stripExtension(path);
                foreach (race; ["human", "aurin", "chua", "draken", "granok", "mechari", "mordesh", "eshara", "demari"])
                    foreach (sex; ["m", "f"])
                    {
                        auto suffix = "_" ~ race ~ "_" ~ sex;
                        if (stem.endsWith(suffix))
                            variants[stem[0 .. $-suffix.length] ~ ".m3"] ~= e.path;
                    }
            }
        });
        Table table(string name) { return Table(read("db/" ~ name ~ ".tbl")); }
        auto display = table("itemdisplay");
        foreach (i; 0 .. display.count)
        {
            ItemAppearance look;
            look.description = display.str(i, "description");
            foreach (field; ["objectModel", "objectModelL", "skinnedModel", "skinnedModelL", "attachedModel"])
            {
                auto model = key(display.str(i, field));
                if (!model.length) continue;
                auto colorField = field.startsWith("object") ? "objectTexture0" :
                    field.startsWith("skinned") ? "skinnedTexture0" : "attachedTexture0";
                auto color = matchFile(display.str(i, colorField));
                if (!color.length) color = matchFile(display.str(i, "armorColorMap"));
                if (auto exact = model in files) addModel(look, exact.path, color);
                if (auto choices = model in variants)
                    foreach (path; *choices) addModel(look, path, color);
            }
            appearances[display.value(i, "ID")] = look;
        }
        Language language;
        auto locale = buildPath(patch, "ClientDataEN.index");
        auto localizedArchive = buildPath(patch, "ClientDataEN.archive");
        if (locale.exists && localizedArchive.exists)
        {
            language = Language(extract(localizedArchive, new Catalog(locale).find("en-US.bin")));
            english = true;
        }
        string[uint] types;
        auto typeTable = table("item2type");
        foreach (i; 0 .. typeTable.count)
            types[typeTable.value(i, "ID")] = language.lookup(typeTable.value(i, "localizedTextId"));
        auto sourceTable = table("itemdisplaysourceentry");
        struct AppearanceRange { uint low, high, display; }
        AppearanceRange[][ulong] sources;
        ulong sourceKey(uint source, uint type) { return (ulong(source) << 32) | type; }
        foreach (i; 0 .. sourceTable.count)
        {
            auto id = sourceTable.value(i, "itemDisplayId");
            sources[sourceKey(sourceTable.value(i, "itemSourceId"), sourceTable.value(i, "item2TypeId"))] ~=
                AppearanceRange(sourceTable.value(i, "itemMinLevel"), sourceTable.value(i, "itemMaxLevel"), id);
        }
        auto records = table("item2");
        items.reserve(records.count);
        foreach (i; 0 .. records.count)
        {
            SourceItem item;
            item.id = records.value(i, "ID");
            item.idText = item.id.to!string;
            item.display = records.value(i, "itemDisplayId");
            auto type = records.value(i, "item2TypeId");
            auto source = records.value(i, "itemSourceId");
            if (source)
            {
                auto candidates = sourceKey(source, type) in sources;
                auto level = records.value(i, "powerLevel");
                if (candidates && candidates.length == 1) item.display = (*candidates)[0].display;
                else if (!item.display && candidates) foreach (candidate; *candidates)
                    if (level >= candidate.low && level <= candidate.high)
                    { item.display = candidate.display; break; }
            }
            item.name = language.lookup(records.value(i, "localizedTextIdName"));
            auto look = item.display in appearances;
            if (!item.name.length && look) item.name = look.description;
            if (!item.name.length) item.name = "Item " ~ item.idText;
            item.type = types.get(type, "");
            item.search = (item.name ~ " " ~ item.type ~ " " ~ (look ? look.description : "")).toLower;
            items ~= item;
        }
        items.sort!((a,b) => a.name == b.name ? a.id < b.id : a.name < b.name);
    }

    private static void addModel(ref ItemAppearance look, string path, string color)
    {
        foreach (m; look.models) if (m.path == path) return;
        look.models ~= SourceModel(path, color);
    }

    string matchFile(string path)
    {
        auto e = key(path) in files;
        return e ? e.path : "";
    }

    Entry entry(string path)
    {
        auto e = key(path) in files;
        enforce(e !is null, "Missing WildStar member " ~ path);
        return *e;
    }
    Bytes read(string path) { return extract(archive, entry(path)); }

    size_t[] search(string query, bool modeled)
    {
        auto terms = query.toLower.split;
        size_t[] found;
        foreach (i, ref item; items)
        {
            auto look = item.display in appearances;
            if (modeled && (!look || !look.models.length)) continue;
            bool matches = true;
            foreach (term; terms)
                if (!item.search.canFind(term) && term != item.idText)
                { matches = false; break; }
            if (matches) found ~= i;
        }
        return found;
    }
}
