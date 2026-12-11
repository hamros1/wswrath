module itemcatalog;

import donors : targetFor;
import binaryio, diffuse, materials, vault;
import std.algorithm : canFind, endsWith, sort, startsWith;
import std.conv : to;
import std.array : array;
import std.exception : enforce;
import std.file : exists;
import std.path : buildPath, stripExtension, baseName, dirName;
import std.string : replace, toLower, split, lastIndexOf, capitalize, join;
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

struct SourceModel { string path, color, armorMap; uint regionFlags; string normalMap, dyeMap; uint dyeChannels, colorSet; }
struct ArmorTile { string name; uint id, x, y, endX, endY; }
struct ArmorPart { ArmorTile tile; Entry member; }
struct ItemAppearance { string description; SourceModel[] models; uint artwork; }
enum GearView { all, raidArt, level50 }

struct SourceItem
{
    uint id, display, colorSet;
    ulong lookKey;
    bool localizedName;
    string name, type, search, idText, category, rawPath, icon;
    string[] sets;
    string destination;
    uint quality, power, requiredLevel;
    bool raidArt;

    string gearInfo() const
    {
        import std.format : format;
        string info = destination;
        if (raidArt) info ~= " · Raid artwork";
        if (requiredLevel) info ~= format(" · Lv %s",requiredLevel);
        if (quality) info ~= format(" · Quality %s",quality);
        if (power) info ~= format(" · Power %s",power);
        return info;
    }
}

// Prefer the matching sex and a human body for humanoid Wrath targets when available.
size_t preferredVariant(SourceModel[] models,string race,bool female)
{
    size_t best; int bestScore=-1;
    foreach(i,m;models)
    {
        auto path=m.path.toLower;
        auto sex=female ? "_f.m3" : "_m.m3";
        int score=path.endsWith(sex) ? 4 : 0;
        auto analogue=(race=="Tauren" || race=="Draenei") ? "draken" : race=="Gnome" ? "chua" : "human";
        if(path.canFind("_"~analogue~"_")) score+=2;
        if(path.canFind("_human_")) ++score;
        if(score>bestScore) { bestScore=score; best=i; }
    }
    return best;
}

private string key(string path) { return path.replace("\\", "/").toLower; }

class WildStarItems
{
    string archive;
    SourceItem[] items;
    ItemAppearance[uint] appearances;
    string[] categories, sets;
    private Entry[string] files;
    private string[string] icons;
    private string[][string] variants;
    private ArmorTile[] armorTiles;
    struct Dye { uint id, row; string name; }
    Dye[] dyes;
    uint[3][uint] colorSets;
    Diffuse dyeRamp;
    bool english;

    this(string patch)
    {
        archive = buildPath(patch, "ClientData.archive");
        auto index = new Catalog(buildPath(patch, "ClientData.index"));
        string[] rawPaths;
        index.walk((e) {
            auto path = key(e.path);
            if (path.endsWith(".m3", ".tex") || path.startsWith("db/item", "db/componentregion", "db/dyecolorramp", "db/charactercreationarmorset"))
                files[path] = e;
            if(path.startsWith("ui/icon/") && path.endsWith(".tex"))
                icons[stripExtension(baseName(path))]=e.path;
            if (path.endsWith(".m3"))
            {
                rawPaths ~= e.path;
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
        auto regions = table("componentregion"), rects = table("componentregionrect");
        string[uint] names;
        foreach (i; 0 .. regions.count)
            if (regions.value(i, "componentMap") == 1)
                names[regions.value(i, "ID")] = regions.str(i, "EnumName");
        foreach (i; 0 .. rects.count)
        {
            auto id = rects.value(i, "regionId");
            if (rects.value(i, "componentLayoutId") != 10 || id >= 32 || id !in names) continue;
            auto tile = ArmorTile(names[id], id, rects.value(i, "rectMinX"), rects.value(i, "rectMinY"),
                rects.value(i, "rectLimX"), rects.value(i, "rectLimY"));
            enforce(tile.x < tile.endX && tile.y < tile.endY && tile.endX <= 1024 && tile.endY <= 1024,
                "Invalid WildStar armor atlas rectangle");
            armorTiles ~= tile;
        }
        auto display = table("itemdisplay");
        uint[string] artKeys;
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
                auto armorMap = display.str(i, "armorColorMap");
                auto flags = display.value(i, "componentRegionFlags");
                if (!color.length) color = matchFile(armorMap);
                auto m = SourceModel(model, color, armorMap, flags, display.str(i, "armorNormalMap"),
                    display.str(i, "armorDyeMap"), display.value(i, "dyeChannelFlags"), display.value(i, "itemColorSetId"));
                if (auto exact = model in files) { m.path = exact.path; addModel(look, m); }
                if (auto choices = model in variants)
                    foreach (path; *choices) { m.path = path; addModel(look, m); }
            }
            if (look.models.length)
            {
                // Exclude the display ID and description. Preserve race variants, material bindings
                // and mesh selectors even if two display records have the same first model.
                string[] signature;
                foreach (field; ["objectModel","objectModelL","skinnedModel","skinnedModelL","attachedModel",
                    "objectTexture0","objectTexture1","skinnedTexture0","skinnedTexture1","attachedTexture0","attachedTexture1",
                    "skinMaskMap","skinColorMap","skinNormalMap","skinDyeMap","armorMaskMap","armorColorMap","armorNormalMap","armorDyeMap"])
                    signature ~= key(display.str(i,field));
                foreach (field; ["componentRegionFlags","dyeChannelFlags","modelMeshId00","modelMeshId01","modelMeshId02",
                    "modelMeshId03","modelTextureIdObject00","modelTextureIdObject01","modelTextureIdSkinned00",
                    "modelTextureIdSkinned01","modelTextureIdAttached00","modelTextureIdAttached01","shaderPreset00","shaderPreset01",
                    "modelAttachmentIdAttached","modelPoseId","modelPoseBlend"])
                    signature ~= display.value(i,field).to!string;
                auto binding = signature.join("|");
                if (binding !in artKeys) artKeys[binding] = cast(uint)artKeys.length + 1;
                look.artwork = artKeys[binding];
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
        auto ramps = table("dyecolorramp"), sets = table("itemcolorset");
        dyeRamp = Diffuse(read("Art/Dev/DyeColor_Armor_Ramp.tex"));
        foreach (i; 0 .. ramps.count)
        {
            uint row = ramps.value(i, "rampIndex"), id = ramps.value(i, "ID");
            if (ramps.value(i, "componentMapEnum") != 1 || !row || row >= dyeRamp.rows) continue;
            auto name = language.lookup(ramps.value(i, "localizedTextIdName"));
            dyes ~= Dye(id, row, name.length ? name : "Dye " ~ id.to!string);
        }
        foreach (i; 0 .. sets.count)
            colorSets[sets.value(i, "ID")] = [sets.value(i, "dyeColorRampId00"),
                sets.value(i, "dyeColorRampId01"), sets.value(i, "dyeColorRampId02")];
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
        auto creation = table("charactercreationarmorset");
        string[][uint] outfits;
        foreach (i; 0 .. creation.count)
        {
            string label = "Starting outfit " ~ creation.value(i,"ID").to!string;
            foreach (slot; 0 .. 12)
            {
                import std.format : format;
                auto id = creation.value(i,format("itemDisplayId%02d",slot));
                if (id && !outfits.get(id,null).canFind(label)) outfits[id] ~= label;
            }
        }
        auto families = table("item2family");
        string[uint] familyNames;
        foreach (i; 0 .. families.count)
            familyNames[families.value(i,"ID")] = language.lookup(families.value(i,"localizedTextId"));
        string[uint] setNames;
        auto namedSets=table("itemset"), runes=table("itemruneinstance");
        foreach(i;0..namedSets.count)
        {
            auto id=namedSets.value(i,"ID");
            auto name=language.lookup(namedSets.value(i,"localizedTextId"));
            setNames[id]=name.length ? name : "Item set " ~ id.to!string;
        }
        uint[uint] runeSet;
        foreach(i;0..runes.count) runeSet[runes.value(i,"ID")]=runes.value(i,"itemSetId");
        bool[string] knownCategories, knownSets;
        knownCategories["Archive / All models"]=true;
        auto records = table("item2");
        items.reserve(records.count);
        foreach (i; 0 .. records.count)
        {
            SourceItem item;
            item.id = records.value(i, "ID");
            item.quality = records.value(i, "itemQualityId");
            item.requiredLevel = records.value(i, "requiredLevel");
            item.power = records.value(i, "powerLevel");
            if (item.power == uint.max) item.power = 0;
            item.colorSet = records.value(i, "itemColorSetId");
            item.idText = item.id.to!string;
            auto iconName=records.str(i,"buttonIcon").toLower.split(":");
            if(iconName.length) item.icon=icons.get(iconName[$-1],"");
            item.display = records.value(i, "itemDisplayId");
            auto type = records.value(i, "item2TypeId");
            auto source = records.value(i, "itemSourceId");
            if (source && (!item.display || item.display !in appearances || !appearances[item.display].models.length))
            {
                auto candidates = sourceKey(source, type) in sources;
                auto level = records.value(i, "powerLevel");
                if (candidates) foreach (candidate; *candidates)
                    if (level >= candidate.low && level <= candidate.high)
                    {
                        auto alternative = candidate.display in appearances;
                        if (alternative && alternative.models.length) { item.display = candidate.display; break; }
                    }
            }
            item.name = language.lookup(records.value(i, "localizedTextIdName"));
            item.localizedName=item.name.length!=0;
            auto plural=item.name.lastIndexOf("{p:");
            if(plural>0 && item.name.endsWith("}")) item.name=item.name[0..plural];
            auto look = item.display in appearances;
            if (!item.name.length && look) item.name = look.description;
            if (!item.name.length) item.name = "Item " ~ item.idText;
            item.type = types.get(type, "");
            item.category = familyNames.get(records.value(i,"item2FamilyId"), "");
            if (item.category == "Weapon") item.category = "Weapons";
            if (!item.category.length) item.category = "Other items";
            if (look && look.models.length)
            {
                auto art = look.models[0];
                item.lookKey = (ulong(look.artwork) << 32) | (item.colorSet ? item.colorSet : art.colorSet);
                auto path = key(art.path);
                if (path.canFind("/armor/"))
                {
                    item.category = "Armor";
                    // A shared base color map identifies a visual set, including its colorway.
                    auto appearance = art.armorMap.length ? stripExtension(baseName(art.armorMap.replace("\\","/"))) :
                        baseName(dirName(art.path));
                    if (appearance.toLower.endsWith("_color")) appearance = appearance[0..$-6];
                    if (appearance.toLower.startsWith("amr_")) appearance = appearance[4..$];
                    if (appearance.length) item.sets ~= appearance.toLower.split("_").join(" ").capitalize;
                }
                else if (path.canFind("/weapon/")) item.category = "Weapons";
                if (item.category == "Armor" || item.category == "Weapons")
                {
                    item.destination = targetFor(path,item.type).name;
                    item.raidArt = path.canFind("/armor/raid/") ||
                        (path.canFind("/weapon/") && baseName(path).split("_").canFind("raid"));
                }
            }
            auto setId=runeSet.get(records.value(i,"itemRuneInstanceId"),0);
            if(setId && setId in setNames) item.sets=[setNames[setId]] ~ item.sets;
            item.sets ~= outfits.get(item.display,null);
            if (item.category == "Armor" && item.lookKey)
                foreach (group; item.sets) knownSets[group] = true;
            knownCategories[item.category] = true;
            item.search = (item.name ~ " " ~ item.type ~ " " ~ item.destination ~ " " ~ (item.raidArt ? "raid " : "") ~ (look ? look.description : "") ~ " " ~ item.sets.join(" ")).toLower;
            items ~= item;
        }
        foreach (path; rawPaths)
        {
            auto components = path.split("/");
            SourceItem raw;
            raw.rawPath = path;
            raw.name = stripExtension(baseName(path));
            raw.category = "Archive / " ~ (components.length > 2 ? components[1] : components[0]);
            if (components.length > 3 && components[1]=="Item") raw.category ~= " / " ~ components[2];
            raw.search = path.toLower;
            items ~= raw;
            knownCategories[raw.category] = true;
        }
        categories = knownCategories.keys.sort.array;
        this.sets = knownSets.keys.sort.array;
        items.sort!((a,b) => a.name == b.name ? a.id < b.id : a.name < b.name);
    }

    // Keep only groups containing visible armor. Count distinct looks before collapsing item aliases.
    size_t[string] availableSets(const(size_t)[] matches)
    {
        bool[ulong][string] seen;
        size_t[string] counts;
        foreach (index; matches)
        {
            auto item = items[index];
            if (item.category != "Armor" || !item.lookKey) continue;
            foreach (group; item.sets)
            {
                if (item.lookKey in seen.get(group,null)) continue;
                seen[group][item.lookKey] = true;
                ++counts[group];
            }
        }
        return counts;
    }

    size_t[] uniqueLooks(size_t[] matches, out size_t[size_t] copies, bool ranked = false)
    {
        size_t[ulong] first;
        size_t[ulong] counts;
        foreach (index; matches)
        {
            auto item=items[index];
            if (!item.lookKey) continue;
            auto previous=item.lookKey in first;
            if (!previous || (!ranked && !items[*previous].localizedName && item.localizedName))
                first[item.lookKey]=index;
            ++counts[item.lookKey];
        }
        size_t[] result;
        foreach(index;matches)
        {
            auto art=items[index].lookKey;
            if(art && first[art]!=index) continue;
            if(art) copies[index]=counts[art];
            result~=index;
        }
        return result;
    }

    private static void addModel(ref ItemAppearance look, SourceModel model)
    {
        foreach (m; look.models) if (m.path == model.path) return;
        look.models ~= model;
    }

    ArmorPart[] armorParts(SourceModel model, string map = null)
    {
        ArmorPart[] parts;
        if (!map.length) map = model.armorMap;
        if (!map.length) return parts;
        auto stem = stripExtension(key(map));
        auto path = key(model.path);
        string sexStem;
        auto separator = stem.lastIndexOf('_');
        if (separator >= 0 && path.endsWith("_f.m3", "_m.m3"))
            sexStem = stem[0 .. separator] ~ path[$-5 .. $-3] ~ stem[separator .. $];
        foreach (tile; armorTiles)
        {
            if (!(model.regionFlags & (1u << tile.id))) continue;
            auto suffix = "." ~ tile.name.toLower ~ ".tex";
            auto member = sexStem.length ? (sexStem ~ suffix) in files : null;
            if (!member) member = (stem ~ suffix) in files;
            if (member) parts ~= ArmorPart(tile, *member);
        }
        return parts;
    }

    // A standard BGRA TEX can be reopened by both the fitting viewer and CLI.
    ubyte[] armorTexture(const(ArmorPart)[] parts)
    {
        enforce(parts.length, "No armor color tiles");
        enum size = 1024u;
        auto tex = colorTex(size, size);
        foreach (ref part; parts)
        {
            auto color = Diffuse(read(part.member.path));
            auto tile = part.tile;
            foreach (y; tile.y .. tile.endY) foreach (x; tile.x .. tile.endX)
            {
                auto i = 112 + 4*(y*size + x);
                tex[i .. i+4] = color.sample((x-tile.x+0.5)/(tile.endX-tile.x),
                    (y-tile.y+0.5)/(tile.endY-tile.y))[];
            }
        }
        return tex;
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

    size_t[] search(string query, bool modeled, string category = "", string group = "", GearView view = GearView.all)
    {
        auto terms = query.toLower.split;
        size_t[] found;
        foreach (i, ref item; items)
        {
            if (view != GearView.all && (!item.lookKey || !item.destination.length)) continue;
            if (view == GearView.raidArt && !item.raidArt) continue;
            if (view == GearView.level50 && item.requiredLevel != 50) continue;
            if (category == "Archive / All models")
            {
                if (!item.rawPath.length) continue;
            }
            else if (category.length && item.category != category) continue;
            if (item.rawPath.length && !category.startsWith("Archive / ")) continue;
            if (group.length && !item.sets.canFind(group)) continue;
            auto look = item.display in appearances;
            if (!item.rawPath.length && modeled && (!look || !look.models.length)) continue;
            bool matches = true;
            foreach (term; terms)
                if (!item.search.canFind(term) && term != item.idText)
                { matches = false; break; }
            if (matches) found ~= i;
        }
        if (view != GearView.all)
            found.sort!((a,b) {
                const x = items[a], y = items[b];
                if (x.quality != y.quality) return x.quality > y.quality;
                if (x.power != y.power) return x.power > y.power;
                if (x.localizedName != y.localizedName) return x.localizedName;
                return a < b;
            });
        return found;
    }
}
