// Stock build-12340 archives, queried on demand through StormLib's read-only API.
module donorarchive;

import binaryio : Bytes;
import core.sys.posix.dlfcn;
import std.algorithm : endsWith, sort;
import std.exception : enforce;
import std.file : dirEntries, exists, isDir, SpanMode;
import std.path : absolutePath, baseName, buildPath, dirName, expandTilde;
import std.process : environment;
import std.string : replace, toLower, toStringz;

private struct Storm
{
    extern(C) nothrow
    {
        bool function(const char*,uint,uint,void**) open;
        bool function(void*) close;
        bool function(void*,const char*,uint,void**) file;
        uint function(void*,uint*) size;
        bool function(void*,void*,uint,uint*,void*) read;
        bool function(void*) release;
    }

    void load()
    {
        if (open) return;
        auto lib=dlopen("libstorm.so.9",RTLD_NOW);
        if (!lib) lib=dlopen("libstorm.so",RTLD_NOW);
        if (!lib)
        {
            auto dir=buildPath(environment.get("XDG_DATA_HOME",expandTilde("~/.local/share")),"wswrath","lib");
            foreach (name; ["libtommath.so.1","libtomcrypt.so.1"])
                if (buildPath(dir,name).exists) dlopen(buildPath(dir,name).toStringz,RTLD_NOW|RTLD_GLOBAL);
            lib=dlopen(buildPath(dir,"libstorm.so.9").toStringz,RTLD_NOW);
        }
        enforce(lib, "Install StormLib (libstorm9) to read Wrath donor archives.");
        Storm loaded;
        static foreach(i,name; ["SFileOpenArchive","SFileCloseArchive","SFileOpenFileEx",
                                "SFileGetFileSize","SFileReadFile","SFileCloseFile"])
        {
            loaded.tupleof[i]=cast(typeof(loaded.tupleof[i]))dlsym(lib,name.ptr);
            enforce(loaded.tupleof[i], "Incomplete StormLib installation");
        }
        this=loaded;
    }
}
private Storm storm;

string cacheRoot()
{
    return buildPath(environment.get("XDG_CACHE_HOME",expandTilde("~/.cache")),"wswrath","donors-12340");
}

string findWrathData()
{
    import std.file : readText, getcwd;
    import std.string : strip;
    auto requested=environment.get("WSWRATH_WOW_DATA","");
    if(requested.length) return absolutePath(requested);
    auto saved=buildPath(cacheRoot,"client-path");
    if (saved.exists)
    {
        auto path=readText(saved).strip;
        if (path.length && path.exists && path.isDir) return path;
    }
    foreach (path;[getcwd(),buildPath(getcwd(),"Data")])
        if(buildPath(path,"lichking.MPQ").exists) return path;
    string[] found;
    auto downloads=expandTilde("~/Downloads");
    if (downloads.exists)
        foreach(e;dirEntries(downloads,SpanMode.shallow))
            if (e.isDir && buildPath(e.name,"Data","lichking.MPQ").exists)
                found~=buildPath(e.name,"Data");
    return found.length==1 ? found[0] : "";
}

final class WrathArchives
{
    private void*[] archives;
    this(string root,bool overlays=false)
    {
        enforce(root.length && root.exists && root.isDir,"Choose your Wrath 3.3.5a Data folder.");
        storm.load();
        scope(failure) close();
        string[string] globals;
        string[][string] locales;
        foreach(e;dirEntries(root,SpanMode.shallow))
        {
            auto name=baseName(e.name).toLower;
            if(e.isFile && name.endsWith(".mpq")) globals[name]=e.name;
            if(e.isDir && name.length==4 && buildPath(e.name,"locale-"~baseName(e.name)~".MPQ").exists)
                locales[name] ~= e.name;
        }
        enforce("lichking.mpq" in globals,"Expected a Wrath Data folder containing lichking.MPQ.");
        auto keys=locales.keys.sort;
        enforce(keys.length,"Missing Wrath locale archives.");
        auto locale="enus" in locales ? "enus" : keys[0];
        string[string] localized;
        foreach(e;dirEntries(locales[locale][0],SpanMode.shallow))
            if(e.isFile) localized[baseName(e.name).toLower]=e.name;
        if(overlays)
        {
            string[] custom;
            foreach(name,path;globals)
                if(name.length==11 && name[0..6]=="patch-" && (name[6]>='a' && name[6]<='z' || name[6]>='4' && name[6]<='9'))
                    custom~=name;
            custom.sort!((a,b)=>a>b);
            foreach(name;custom)
            {
                void* handle;
                enforce(storm.open(globals[name].toStringz,0,0x100,&handle),"Cannot open "~name);
                archives~=handle;
            }
        }
        foreach(prefix;["patch-3","patch-2","patch","lichking","expansion","common-2","common","locale"])
        {
            string localName=prefix~"-locale-"~locale~".mpq";
            if(prefix=="locale") localName="locale-"~locale~".mpq";
            if(prefix[0]=='p') localName="patch-"~locale~prefix[5..$]~".mpq";
            foreach (file; [globals.get(prefix~".mpq",""),localized.get(localName,"")])
            {
                if(!file.length) continue;
                void* handle;
                enforce(storm.open(file.toStringz,0,0x100,&handle),"Cannot open Wrath archive "~file);
                archives~=handle;
            }
        }
    }

    Bytes read(string member)
    {
        auto name=member.replace("/","\\").toStringz;
        foreach(archive;archives)
        {
            void* file;
            if(!storm.file(archive,name,0,&file)) continue;
            scope(exit) storm.release(file);
            uint high, count;
            auto size=storm.size(file,&high);
            enforce(!high && size<=128*1024*1024,"Invalid Wrath member size: "~member);
            auto result=new ubyte[size];
            enforce(storm.read(file,result.ptr,size,&count,null) && count==size,"Cannot read "~member);
            return result;
        }
        return null;
    }

    void close()
    {
        foreach(handle;archives) storm.close(handle);
        archives=null;
    }
}
