module attachments;

import binaryio, fitting, mesh;
import std.exception : enforce;
import std.math : isFinite;

private enum recordsHeader = 0xf0;
private enum lookupHeader = 0xf8;
private enum recordSize = 40;

struct Socket
{
    uint id;
    Vec3 position;
}

struct WeaponSockets
{
    Socket[] records;
    ushort[] lookup;
}

private Bytes donorArray(Bytes file, size_t header, uint stride)
{
    auto count = number!uint(file, header);
    auto offset = number!uint(file, header+4);
    enforce(!count || offset >= 304, "Invalid donor M2 array offset");
    return span(file, offset, ulong(count)*stride);
}

WeaponSockets readWeaponSockets(Bytes file)
{
    enforce(file.length >= 304 && file[0 .. 4] == cast(Bytes)"MD20" && number!uint(file,4) == 264,
            "Expected a Wrath v264 donor weapon");
    auto records = donorArray(file, recordsHeader, recordSize);
    auto lookup = donorArray(file, lookupHeader, 2);
    auto bones = donorArray(file, 0x2c, 88);
    enforce(records.length && lookup.length, "Donor weapon has no attachment points or lookup");
    WeaponSockets sockets;
    sockets.records.length = records.length / recordSize;
    sockets.lookup.length = lookup.length / 2;
    foreach (i, ref socket; sockets.records)
    {
        auto at = i*recordSize;
        socket.id = number!uint(records, at);
        enforce(number!ushort(records, at+4) < bones.length / 88, "Invalid donor attachment bone");
        Vec3 p;
        foreach (j, ref coord; p)
        {
            coord = number!float(records, at+8+4*j);
            enforce(coord.isFinite, "Nonfinite donor attachment position");
        }
        // Wrath stores the bind-pose point in model coordinates. A bone pivot
        // is the rotation center, not an extra translation to add here.
        socket.position = p;
    }
    bool hasEnchantPoint;
    foreach (slot, ref entry; sockets.lookup)
    {
        entry = number!ushort(lookup, 2*slot);
        if (entry == ushort.max) continue;
        enforce(entry < sockets.records.length, "Invalid donor attachment lookup index");
        if (slot < 5) hasEnchantPoint = true;
    }
    enforce(hasEnchantPoint, "Donor has no mapped enchant attachment in slots 0 through 4");
    return sockets;
}

RigidFit socketFit(const(Vec3)[] donor, const(Vec3)[] weapon, const(size_t)[] anchors)
{
    // CLI landmarks always list the custom mesh first.
    return RigidFit(donor, anchors[$/2 .. $], weapon, anchors[0 .. $/2]);
}

WeaponSockets fitWeaponSockets(Bytes file, const Mesh weapon, const(size_t)[] anchors)
{
    auto fit = socketFit(referencePositions(file), meshPositions(weapon), anchors);
    auto sockets = readWeaponSockets(file);
    foreach (ref socket; sockets.records) socket.position = fit.position(socket.position);
    return sockets;
}

void writeSockets(ref ubyte[] model, const WeaponSockets sockets)
{
    if (!sockets.records.length) return;
    auto first = arrayBlock(model, recordsHeader, sockets.records.length, recordSize);
    foreach (i, ref socket; sockets.records)
    {
        auto at = first + i*recordSize;
        put(model, at, socket.id);
        // All exported geometry and its sockets are bound to root bone zero.
        foreach (j, coord; socket.position) put(model, at+8+4*j, coord);
        auto track = at+20;
        put(model, track+2, ushort.max); // standalone, stepped, active in Stand
        auto times = arrayBlock(model, track+4, 1, 8);
        auto keys = arrayBlock(model, track+12, 1, 8);
        arrayBlock(model, times, 1, 4); // timestamp zero
        auto value = arrayBlock(model, keys, 1, 1);
        model[value] = 1;
    }
    auto lookup = arrayBlock(model, lookupHeader, sockets.lookup.length, 2);
    foreach (slot, entry; sockets.lookup) put(model, lookup+2*slot, entry);
}
