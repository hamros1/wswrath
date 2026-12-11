// Resolve Wrath display templates and rigid donor geometry from the same item record.
module donors;

import attachments, binaryio, donorarchive, fitting, mesh;
import std.algorithm : startsWith, canFind, endsWith, max, sort;
import std.array : split;
import std.conv : to;
import std.digest : toHexString;
import std.digest.sha : sha1Of;
import std.exception : enforce;
import std.file : exists, mkdirRecurse, remove, rename, write;
import std.math : abs, isFinite;
import std.path : baseName, buildPath, stripExtension;
import std.string : indexOf, toLower, replace;
import std.uuid : randomUUID;

struct Target { string name; uint slot; int subclass = -1; }
immutable Target[] weaponTypes = [
    Target("Dagger",13,15),Target("Fist weapon",13,13),Target("One-handed sword",13,7),
    Target("Two-handed sword",17,8),Target("One-handed axe",13,0),Target("Two-handed axe",17,1),
    Target("One-handed mace",13,4),Target("Two-handed mace",17,5),Target("Staff",17,10),
    Target("Polearm",17,6),Target("Gun",26,3),Target("Wand",26,19)
];

Target targetFor(string source,string itemType="")
{
    auto path=source.toLower, type=itemType.toLower;
    auto weaponDir=path.indexOf("/weapon/");
    auto fileName=baseName(path);
    string family;
    if(weaponDir>=0) family=path[weaponDir+8..$].split("/")[0];
    else
    {
        auto parts=fileName.split("_");
        if(parts.length>1) family=parts[0]=="wpn" ? parts[1] : parts[0];
    }
    if(weaponDir>=0 || !fileName.startsWith("amr_"))
    {
        switch(family)
        {
        case "claws": return weaponTypes[0];
        case "psyblade", "sword_1hand","sword1h", "sawblade": return weaponTypes[2];
        case "sword_2hand","sword2h": return weaponTypes[3];
        case "axe_1hand": return weaponTypes[4];
        case "mace", "wrench", "shock_paddle": return weaponTypes[6];
        case "hammer_2h": return weaponTypes[7];
        case "staff": return weaponTypes[8];
        case "spear_2h", "scythe": return weaponTypes[9];
        case "cannon","heavygun2h","pistol","rifle","arm_cannon", "heavygun", "pistols_1h", "rifle_2h": return weaponTypes[10];
        case "scepter": return weaponTypes[11];
        default: return Target.init;
        }
    }
    if (!path.canFind("/armor/") && !fileName.startsWith("amr_")) return Target.init;
    int armorClass=type.canFind("heavy") || path.canFind("/heavy/") ? 4 :
        type.canFind("medium") || path.canFind("/medium/") ? 2 :
        type.canFind("light") || path.canFind("/light/") ? 1 : -1;
    auto file="_"~stripExtension(baseName(path))~"_";
    foreach (pair; [Target("Head",1),Target("Shoulders",3),Target("Chest",5),Target("Pants",7),
                    Target("Boots",8),Target("Gloves",10),Target("Buckle",6),Target("Bracers",9),
                    Target("Cloak",16),Target("Shield",14)])
        if(file.canFind("_"~pair.name.toLower~"_"))
            return Target(pair.name,pair.name=="Chest" && type.canFind("robe") ? 20 : pair.slot,
                          pair.slot==14 ? 6 : armorClass);
    return Target.init;
}

Target weaponTarget(string path,string overrideType)
{
    if (!overrideType.length) return targetFor(path);
    foreach(target;weaponTypes) if(target.name.toLower==overrideType.toLower) return target;
    throw new Exception("Unknown Wrath weapon type " ~ overrideType);
}

private struct Table
{
    Bytes rows, strings;
    uint stride;
    this(Bytes data,uint fields)
    {
        enforce(data.length>=20 && data[0..4]==cast(Bytes)"WDBC" && number!uint(data,8)==fields &&
            number!uint(data,12)==fields*4,"Expected build-12340 Wrath item DBC");
        stride=fields*4;
        rows=span(data,20,ulong(number!uint(data,4))*stride);
        strings=span(data,20+rows.length,number!uint(data,16));
    }
    string text(Bytes row,uint column) const
    {
        auto pos=number!uint(row,column*4);
        enforce(pos<strings.length,"Invalid display name offset");
        auto tail=cast(string)strings[pos..$];
        auto end=tail.indexOf('\0');
        enforce(end>=0,"Unterminated display name");
        return tail[0..end];
    }
}
private struct Look { string left,right,cape; uint regions; uint[3] groups; }
private struct Item { uint id, display, itemClass, subclass, slot; }
private struct Shape { double flat, thin; }
private Shape shape(const(Vec3)[] vertices)
{
    enforce(vertices.length,"Empty donor geometry");
    Vec3 lo=vertices[0], hi=lo;
    foreach(p;vertices) foreach(j;0..3)
    {
        enforce(p[j].isFinite,"Nonfinite donor geometry");
        if(p[j]<lo[j]) lo[j]=p[j];
        if(p[j]>hi[j]) hi[j]=p[j];
    }
    float[3] edges; edges[]=hi[]-lo[];
    edges[].sort();
    enforce(edges[2]>0,"Degenerate donor geometry");
    return Shape(edges[1]/edges[2],edges[0]/edges[2]);
}

struct DonorMatch
{
    uint item, display;
    string name,path,second;
    uint[3] groups;
    string label(Target target) const
    {
        return target.name~" · "~(name.length ? name~" · " : "")~"display "~display.to!string;
    }
}

final class DonorLibrary
{
    private WrathArchives archives;
    private Item[] items;
    private Look[uint] looks;
    private struct Geometry { bool valid; Shape shape; }
    private Geometry[string] models;
    private string[string] cached;

    this(string data)
    {
        archives=new WrathArchives(data);
        scope(failure) archives.close();
        auto displays=Table(archives.read("DBFilesClient/ItemDisplayInfo.dbc"),25);
        auto defs=Table(archives.read("DBFilesClient/Item.dbc"),8);
        for(size_t off=0;off<displays.rows.length;off+=displays.stride)
        {
            auto row=displays.rows[off..off+displays.stride];
            Look look;
            look.left=displays.text(row,1); look.right=displays.text(row,2); look.cape=displays.text(row,3);
            foreach(j,ref g;look.groups) g=number!uint(row,28+4*j);
            foreach(i;0..8u) if(displays.text(row,15+i).length) look.regions |= 1u<<i;
            looks[number!uint(row,0)]=look;
        }
        for(size_t off=0;off<defs.rows.length;off+=defs.stride)
        {
            auto row=defs.rows[off..off+defs.stride];
            auto item=Item(number!uint(row,0),number!uint(row,20),number!uint(row,4),number!uint(row,8),number!uint(row,24));
            if ((item.itemClass==2 || item.itemClass==4) && item.display in looks) items~=item;
        }
        items.sort!((a,b)=>a.id<b.id);
    }

    void close() { archives.close(); }

    private Geometry geometry(string member,bool weapon)
    {
        if(auto info=member in models) return *info;
        Geometry result;
        try
        {
            auto data=archives.read(member);
            if(data.length)
            {
                result.shape=shape(referencePositions(data));
                if(weapon) readWeaponSockets(data);
                result.valid=true;
            }
        }
        catch(Exception) { /* Unusable donors are excluded from the fit. */ }
        return models[member]=result;
    }

    private string extractPair(string member)
    {
        if(auto path=member in cached) return *path;
        string result;
        auto model=archives.read(member);
        auto skin=archives.read(stripExtension(member)~"00.skin");
        if(model.length && skin.length)
        {
            import std.digest.sha : SHA1;
            SHA1 sum; sum.start(); sum.put(model); sum.put(skin);
            auto folder=buildPath(cacheRoot,toHexString(sum.finish()).idup);
            mkdirRecurse(folder);
            auto file=buildPath(folder,baseName(member));
            void save(string path,Bytes bytes)
            {
                if(path.exists) return;
                auto tmp=path~"."~randomUUID().toString;
                scope(exit) if(tmp.exists) remove(tmp);
                write(tmp,bytes); rename(tmp,path);
            }
            try
            {
                auto vertices=number!uint(model,0x3c);
                auto remap=skinArray(skin,4,2), tri=skinArray(skin,12,2);
                enforce(tri.length && tri.length%6==0,"Invalid skin triangles");
                for(size_t i=0;i<tri.length;i+=2)
                    enforce(number!ushort(remap,2UL*number!ushort(tri,i))<vertices,"Invalid skin vertex");
                save(file,model); save(stripExtension(file)~"00.skin",skin);
                result=file;
            }
            catch(Exception) { /* Try the next ranked, complete geometry pair. */ }
        }
        return cached[member]=result;
    }

    private static string member(string stem,string folder,string suffix="")
    {
        if(!stem.length || stem.canFind("/") || stem.canFind("\\") || stem.canFind("..")) return "";
        return "Item/ObjectComponents/"~folder~"/"~stripExtension(stem)~suffix~".m2";
    }

    DonorMatch choose(Target target,const(Vec3)[] source,string raceSex="",bool raid=false)
    {
        if(!target.slot) return DonorMatch.init;
        bool weapon=target.slot==13 || target.slot==17 || target.slot==26;
        bool rigid=weapon || target.slot==1 || target.slot==3 || target.slot==14;
        if(target.slot==1 && raceSex.length!=3) return DonorMatch.init;
        auto desired=rigid ? shape(source) : Shape.init;
        struct Ranked { Item item; string first,second; double score; }
        Ranked[] pool;
        bool[string] known;
        foreach(item;items)
        {
            if(item.itemClass!=(weapon ? 2 : 4)) continue;
            if(target.subclass>=0 && item.subclass!=target.subclass) continue;
            if(item.slot!=target.slot && !(target.slot==13 && item.slot==21) &&
                !(target.slot==26 && item.slot==15)) continue;
            auto look=looks[item.display];
            double score=0;
            if(item.slot!=target.slot) score+=0.04;
            string first, second;
            if(rigid)
            {
                auto folder=weapon ? "Weapon" : target.slot==1 ? "Head" : target.slot==3 ? "Shoulder" : "Shield";
                first=member(look.left,folder,target.slot==1 ? "_"~raceSex : "");
                if (!first.length) continue;
                if(target.slot==3)
                {
                    second=member(look.right,folder);
                    if(!second.length) continue;
                }
                // Compare different materials and hand restrictions independently.
                auto key=first~"|"~second~"|"~item.subclass.to!string~"|"~item.slot.to!string;
                if(key in known) continue;
                known[key]=true;
                auto info=geometry(first,weapon);
                if(!info.valid) continue;
                score+=abs(info.shape.flat-desired.flat)+abs(info.shape.thin-desired.thin);
                auto name=first.toLower;
                if(weapon)
                {
                    string prefix;
                    switch(target.subclass)
                    {
                        case 0,1: prefix="axe"; break;
                        case 4,5: prefix="mace"; break;
                        case 7,8: prefix="sword"; break;
                        case 15: prefix="knife"; break;
                        case 3: prefix="firearm"; break;
                        case 10: prefix="stave"; break;
                        case 19: prefix="wand"; break;
                        default: break;
                    }
                    if(prefix.length && !baseName(name).startsWith(prefix)) score+=0.4;
                    if(target.slot==17 && name.canFind("_1h_") || target.slot==13 && name.canFind("_2h_"))
                        score+=0.4;
                }
                if(raid && (name.canFind("raid") || name.canFind("ulduar") || name.canFind("icecrown")))
                    score-=0.035;
            }
            else
            {
                uint relevant;
                switch(target.slot)
                {
                case 5,20: relevant=0x18; break;
                case 6: relevant=0x10; break;
                case 7: relevant=0x60; break;
                case 8: relevant=0xc0; break;
                case 9: relevant=2; break;
                case 10: relevant=6; break;
                case 16: if(!look.cape.length) continue; break;
                default: break;
                }
                if(relevant && !(look.regions & relevant)) continue;
                if(relevant && (look.regions & relevant)!=relevant) score+=0.2;
            }
            pool~=Ranked(item,first,second,score);
        }
        pool.sort!((a,b)=>a.score==b.score ? a.item.id<b.item.id : a.score<b.score);
        foreach(p;pool)
        {
            auto result=DonorMatch(p.item.id,p.item.display);
            result.groups=looks[p.item.display].groups;
            if(!rigid) return result;
            result.path=extractPair(p.first);
            if(!result.path.length) continue;
            if(p.second.length)
            {
                result.second=extractPair(p.second);
                if(!result.second.length) continue;
            }
            result.name=stripExtension(baseName(result.path));
            return result;
        }
        return DonorMatch.init;
    }
}
