module vault;

import binaryio;
import std.algorithm : countUntil;
import std.digest.sha : sha1Of;
import std.exception : enforce;
import std.mmfile : MmFile;
import std.process : spawnProcess, wait, Config;
import std.stdio : File, stderr;
import std.string : toLower, replace;
import etc.c.zlib : uncompress, Z_OK;
pragma(lib, "z");

private final class Pack
{
    MmFile mapping;
    Bytes file, entries, root;
    this(string path, string kind, uint versionNumber)
    {
        mapping = new MmFile(path);
        file = cast(Bytes)mapping[];
        enforce(span(file, 0, 4) == cast(Bytes)"KCAP" && number!uint(file,4) == 1, "Invalid PACK header");
        entries = span(file, number!ulong(file,0x218), 16UL * number!uint(file,0x220));
        root = entry(number!ulong(file,0x228));
        enforce(span(root,0,4) == cast(Bytes)kind && number!uint(root,4) == versionNumber,
                "Unexpected PACK root type or version");
    }
    Bytes entry(ulong id)
    {
        enforce(id < entries.length / 16, "Invalid PACK entry number");
        return span(file, number!ulong(entries, id*16), number!ulong(entries, id*16+8));
    }
}

struct Entry
{
    string path;
    uint codec;
    ulong size, packedSize;
    ubyte[20] hash;
}

final class Catalog
{
    private Pack pack;
    this(string indexPath) { pack = new Pack(indexPath, "XDIA", 1); }

    void walk(scope void delegate(Entry) visit)
    {
        bool[uint] visited;
        void directory(uint id, string prefix, size_t depth)
        {
            enforce(depth < 256 && id !in visited, "Cycle or excessive index depth");
            visited[id] = true;
            auto data = pack.entry(id);
            uint dirs = number!uint(data, 0), files = number!uint(data, 4);
            ulong filesAt = 8UL + 8UL*dirs, namesAt = filesAt + 56UL*files;
            enforce(namesAt <= data.length, "Truncated directory");
            string nameAt(uint offset)
            {
                auto p = namesAt + offset;
                enforce(p < data.length, "Invalid filename offset");
                auto text = data[cast(size_t)p .. $];
                auto end = text.countUntil(ubyte(0));
                enforce(end > 0, "Invalid index filename");
                return cast(string)text[0 .. end].idup;
            }
            foreach (i; 0 .. files)
            {
                auto row = filesAt + i*56UL;
                Entry e;
                e.path = prefix ~ nameAt(number!uint(data,row));
                e.codec = number!uint(data,row+4);
                e.size = number!ulong(data,row+16);
                e.packedSize = number!ulong(data,row+24);
                e.hash[] = span(data,row+32,20);
                visit(e);
            }
            foreach (i; 0 .. dirs)
            {
                auto row = 8UL + i*8UL;
                directory(number!uint(data,row+4), prefix ~ nameAt(number!uint(data,row)) ~ "/", depth+1);
            }
        }
        directory(number!uint(pack.root,12), "", 0);
    }
    Entry find(string path)
    {
        auto wanted = path.replace("\\","/").toLower;
        Entry found;
        walk((entry) { if (entry.path.toLower == wanted) found = entry; });
        enforce(found.path.length != 0, "Path absent from index: " ~ path);
        return found;
    }
}

Bytes extract(string archivePath, Entry e)
{
    auto pack = new Pack(archivePath, "CRAA", 2);
    scope(exit) destroy(pack.mapping); // The decoded result owns its bytes.
    auto table = pack.entry(number!uint(pack.root,12));
    auto count = number!uint(pack.root,8);
    enforce(count <= table.length/32, "Truncated archive hash table");
    enforce(e.size > 0 && e.size <= 512UL*1024*1024 && e.packedSize <= 512UL*1024*1024,
            "Unsupported member size (expected 1 byte to 512 MiB)");
    foreach (i; 0 .. count)
    {
        auto row = table[i*32UL .. i*32UL+32];
        if (row[4 .. 24] != e.hash[]) continue;
        auto packed = pack.entry(number!uint(row,0));
        enforce(number!ulong(row,24) == e.packedSize && e.packedSize <= packed.length,
                "Index/archive size mismatch");
        packed = packed[0 .. cast(size_t)e.packedSize];
        auto data = new ubyte[cast(size_t)e.size];
        switch (e.codec)
        {
        case 0:
        case 1:
            enforce(packed.length == data.length, "Invalid stored size");
            data[] = packed;
            break;
        case 3:
            import core.stdc.config : c_ulong;
            c_ulong len = data.length;
            enforce(uncompress(data.ptr, &len, packed.ptr, packed.length) == Z_OK && len == data.length,
                    "Invalid zlib member");
            break;
        case 5:
            auto input = File.tmpfile();
            input.rawWrite(span(packed,0,5));
            ubyte[] sizeField = new ubyte[8];
            put(sizeField,0,e.size);
            input.rawWrite(sizeField);
            input.rawWrite(packed[5 .. $]);
            input.rewind();
            auto output = File.tmpfile();
            auto pid = spawnProcess(["xz","--format=lzma","--decompress","--stdout","--memlimit-decompress=128MiB"],
                                    input, output, stderr, null, Config.retainStdout);
            enforce(wait(pid) == 0, "LZMA decode failed (xz required)");
            output.rewind();
            enforce(output.rawRead(data).length == data.length, "Short LZMA member");
            break;
        default: import std.format : format; throw new Exception(format("Unsupported archive member codec %s (stored %s, decoded %s)", e.codec, e.packedSize, e.size));
        }
        // Retail archives key the stored payload; some repackers key decoded bytes.
        enforce(sha1Of(packed) == e.hash || sha1Of(data) == e.hash, "Member SHA-1 mismatch");
        return data;
    }
    throw new Exception("Member hash missing from archive");
}
