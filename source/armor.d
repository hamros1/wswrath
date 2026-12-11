module armor;

import binaryio, display;
import std.algorithm : canFind;
import std.exception : enforce;
import std.path : buildPath;

// Build 12340 composites body textures at up to 512 × 512.
enum clientTexelScale = 2;

struct Region
{
    string key, folder;
    int x, y, w, h; // rectangles in the 256-unit Wrath character atlas

    Region scaled(int factor) const
    {
        return Region(key,folder,x*factor,y*factor,w*factor,h*factor);
    }
}

immutable Region[] regions = [
    Region("AU", "ArmUpperTexture", 0, 0, 128, 64), Region("AL", "ArmLowerTexture", 0, 64, 128, 64),
    Region("HA", "HandTexture", 0, 128, 128, 32), Region("TU", "TorsoUpperTexture", 128, 0, 128, 64),
    Region("TL", "TorsoLowerTexture", 128, 64, 128, 32), Region("LU", "LegUpperTexture", 128, 96, 128, 64),
    Region("LL", "LegLowerTexture", 128, 160, 128, 64), Region("FO", "FootTexture", 128, 224, 128, 32),
    Region("cape", "Cape", 0, 0, 256, 256)
];

size_t regionIndex(string key)
{
    foreach (i, ref region; regions) if (region.key == key) return i;
    throw new Exception("Unknown armor region " ~ key);
}

string textureFile(string root, string name, size_t index, string sex)
{
    auto r = regions[index];
    enforce(["U", "M", "F"].canFind(sex), "Texture variant must be U, M or F");
    if (r.key == "cape")
    {
        enforce(sex == "U", "Cape uses a single unsuffixed texture");
        return buildPath(root, "Item", "ObjectComponents", r.folder, name ~ ".blp");
    }
    return buildPath(root, "Item", "TextureComponents", r.folder, name ~ "_" ~ r.key ~ "_" ~ sex ~ ".blp");
}

ubyte[] armorDisplay(Bytes file, string slot, uint donor, uint id, string name,
                     string[] selected, string icon)
{
    if (slot == "head" || slot == "shield" || slot == "offhand")
    {
        enforce(!selected.length, "Rigid models embed their diffuse texture");
        return addDisplay(file, donor, id, name, icon);
    }
    string[uint] fields;
    if (slot == "cloak" || slot == "cape")
    {
        enforce(!selected.length, "The cloak uses the cape texture");
        fields[3] = name;
    }
    else if (["chest", "robe", "shirt", "tabard", "waist", "belt", "legs", "feet", "boots", "wrist",
              "bracers", "hands", "gloves"].canFind(slot))
    {
        enforce(selected.length, "Give the painted regions, e.g. TU TL");
        foreach (j; 0u .. 8u) fields[15 + j] = "";
        foreach (key; selected)
        {
            auto i = regionIndex(key);
            enforce(i < 8, "Cape is separate from the body atlas");
            fields[15 + cast(uint)i] = name ~ "_" ~ key;
        }
    }
    else
    {
        enforce(["neck", "finger", "ring", "trinket", "relic"].canFind(slot), "Unknown armor slot " ~ slot);
        enforce(!selected.length, "This slot uses only the donor appearance and inventory icon");
    }
    if (icon.length) fields[5] = icon;
    return cloneDisplay(file, donor, id, fields);
}
