module characterlibrary;

import armorscene : races, sexes, modelStem, asset;
import binaryio : span, number, Bytes;
import scene : loadFile;
import std.algorithm : endsWith;
import std.exception : enforce;
import std.file : exists, mkdirRecurse, mkdir, rename, rmdirRecurse;
import std.path : absolutePath, dirName;
import std.process : execute, environment, Config;
import std.uuid : randomUUID;

// Extract only the character geometry and animation headers used by this preview.
// Stock 12340 embeds the five supported motion clips in each character M2.
void prepareCharacters(string data,string destination)
{
    data=absolutePath(data);
    destination=absolutePath(destination);
    enforce(!destination.exists,"Character library destination already exists");
    enforce(asset(data,"common.MPQ").exists,"Choose the 3.3.5a client Data directory");
    mkdirRecurse(dirName(destination));
    auto staging=destination~".tmp-"~randomUUID().toString();
    mkdir(staging);
    scope(failure) rmdirRecurse(staging);
    string[] members;
    foreach (r;0..races.length) foreach (s;0..sexes.length)
    {
        auto stem=modelStem(r,s);
        members~=stem~".M2"; members~=stem~"00.skin";
    }
    auto tool=environment.get("SMPQ","smpq");
    foreach (archive; ["patch-3.MPQ","patch-2.MPQ","patch.MPQ","lichking.MPQ",
                        "expansion.MPQ","common-2.MPQ","common.MPQ"])
    {
        auto file=asset(data,archive);
        if (!file.exists) continue;
        string[] missing;
        foreach (member; members) if (!asset(staging,member).exists) missing~=member;
        if (!missing.length) break;
        // A member may live in a lower-priority archive. Verify the complete
        // result before publishing the directory.
        execute([tool,"-x",file]~missing,null,Config.none,8192,staging);
    }
    foreach (member; members)
    {
        auto path = asset(staging, member);
        enforce(path.exists, "Missing character asset " ~ member);
        auto file = loadFile(path);
        if (member.endsWith(".M2"))
            enforce(span(file, 0, 4) == cast(Bytes)"MD20" && number!uint(file, 4) == 264,
                    "Expected a Wrath character model in " ~ member);
        else enforce(span(file, 0, 4) == cast(Bytes)"SKIN", "Invalid character skin " ~ member);
    }
    rename(staging,destination);
}
