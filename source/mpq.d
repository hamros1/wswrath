module mpq;

import binaryio;
import std.algorithm : sort;
import std.ascii : toUpper;
import std.exception : enforce;
import std.file : dirEntries, SpanMode, isSymlink, read, getSize;
import std.path : absolutePath, relativePath;
import std.string : replace, join, toUpperCase = toUpper;

private uint[1280] makeTable()
{
    uint[1280] table;
    uint seed = 0x100001;
    foreach (i; 0 .. 256)
        foreach (kind; 0 .. 5)
        {
            seed = (seed * 125 + 3) % 0x2aaaab;
            uint hi = seed << 16;
            seed = (seed * 125 + 3) % 0x2aaaab;
            table[kind*256+i] = hi | (seed & 0xffff);
        }
    return table;
}
private immutable crypto = makeTable();

private uint nameHash(string name, uint kind)
{
    uint a = 0x7fed7fed, b = 0xeeeeeeee;
    foreach (ch; name)
    {
        ubyte c = cast(ubyte)toUpper(ch);
        a = crypto[kind*256+c] ^ (a+b);
        b += c + a + (b << 5) + 3;
    }
    return a;
}

private void encrypt(ref ubyte[] table, string keyName)
{
    uint key = nameHash(keyName, 3), seed = 0xeeeeeeee;
    foreach (i; 0 .. table.length/4)
    {
        auto word = number!uint(table,4*i);
        seed += crypto[0x400+(key & 255)];
        put(table,4*i,word ^ (key+seed));
        key = ((~key << 21) + 0x11111111) | (key >> 11);
        seed += word + (seed << 5) + 3;
    }
}

// MPQ v0, neutral locale, uncompressed files. Sorted paths produce identical
// archives across runs. Only package a directory deliberately staged for WoW.
ubyte[] packDirectory(string root)
{
    root = absolutePath(root);
    string[] names;
    string[string] paths;
    bool[string] known;
    ulong payloadSize;
    foreach (entry; dirEntries(root, SpanMode.depth, false))
    {
        enforce(!entry.isSymlink, "Symbolic links cannot be staged");
        if (!entry.isFile) continue;
        auto name = relativePath(entry.name,root).replace("/","\\");
        foreach (char c; name) enforce(c >= 32 && c < 127, "MPQ names must be printable ASCII");
        auto key = name.toUpperCase;
        enforce(key != "(LISTFILE)" && key !in known, "Reserved or duplicate MPQ name");
        known[key] = true;
        names ~= name;
        paths[name] = entry.name;
        payloadSize += getSize(entry.name);
        enforce(names.length < 65536 && payloadSize <= 512UL*1024*1024, "Staging limit exceeded");
    }
    enforce(names.length != 0, "Empty staging directory");
    names ~= "(listfile)";
    names.sort();
    auto list = names.join("\r\n") ~ "\r\n";
    uint slots = 2;
    while (slots < names.length*2) slots *= 2;
    auto hashes = new ubyte[slots*16];
    hashes[] = 255;
    auto blocks = new ubyte[names.length*16];
    auto archive = new ubyte[32];
    archive[0 .. 4] = cast(Bytes)"MPQ\x1a";
    put(archive,4,32u);
    put(archive,14,ushort(3));
    foreach (i,name; names)
    {
        Bytes data = name == "(listfile)" ? cast(Bytes)list : cast(Bytes)read(paths[name]);
        auto slot = nameHash(name,0) & (slots-1);
        while (number!uint(hashes,slot*16+12) != uint.max) slot = (slot+1) & (slots-1);
        put(hashes,slot*16,nameHash(name,1));
        put(hashes,slot*16+4,nameHash(name,2));
        put(hashes,slot*16+8,0u);
        put(hashes,slot*16+12,cast(uint)i);
        put(blocks,i*16,cast(uint)archive.length);
        put(blocks,i*16+4,cast(uint)data.length);
        put(blocks,i*16+8,cast(uint)data.length);
        put(blocks,i*16+12,0x81000000u);
        archive ~= data;
    }
    encrypt(hashes,"(hash table)");
    encrypt(blocks,"(block table)");
    put(archive,16,cast(uint)archive.length);
    archive ~= hashes;
    put(archive,20,cast(uint)archive.length);
    archive ~= blocks;
    put(archive,8,cast(uint)archive.length);
    put(archive,24,slots);
    put(archive,28,cast(uint)names.length);
    return archive;
}
