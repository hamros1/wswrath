module armorscene;

import mesh : Mesh;
import animation, armor, binaryio, contact, diffuse, fitting, mesh, scene;
import std.algorithm : canFind;
import std.conv : to;
import std.exception : enforce;
import std.file : exists;
import std.format : format;
import std.path : absolutePath, buildPath, dirName, stripExtension, expandTilde;
import std.string : indexOf, toLower;

enum previewTexelScale=4;

enum races=["Human","Orc","Dwarf","NightElf","Scourge","Tauren","Gnome","Troll","BloodElf","Draenei"];
enum raceLabels=["Human","Orc","Dwarf","Night Elf","Undead","Tauren","Gnome","Troll","Blood Elf","Draenei"];
enum raceCodes=["Hu","Or","Dw","Ni","Sc","Ta","Gn","Tr","Be","Dr"];
enum sexes=["Male","Female"];
// Body texture compositing proceeds from inner to outer clothing.
enum slots=["Shirt","Legs","Chest / robe","Boots","Tabard","Belt","Bracers","Gloves","Cloak",
            "Helmet","Shoulders","Shield","Offhand"];
enum capeSlot=8, headSlot=9, shoulderSlot=10, shieldSlot=11, offhandSlot=12;

int armorSlot(string name)
{
    auto key = name.toLower;
    switch (key)
    {
    case "head": return headSlot;
    case "chest", "robe": return 2;
    case "feet": return 3;
    case "waist","buckle": return 5;
    case "pants": return 1;
    case "wrist": return 6;
    case "hands": return 7;
    case "cape": return capeSlot;
    default:
        foreach (i, slot; slots) if (slot.toLower == key) return cast(int)i;
        throw new Exception("Unknown armor slot: " ~ name);
    }
}

string defaultLibrary()
{
    import std.process : environment;
    return buildPath(environment.get("XDG_CACHE_HOME",expandTilde("~/.cache")),"wswrath","characters-12340");
}

string modelStem(size_t race,size_t sex)
{
    return buildPath("Character",races[race],sexes[sex],races[race]~sexes[sex]);
}

// Resolve MPQ-style case-insensitive names in a loose, extracted directory.
string asset(string root,string relative)
{
    import std.algorithm : splitter;
    string result=root;
    foreach (component; relative.splitter('/'))
    {
        enforce(component.length && component!=".." && component!=".","Invalid asset path");
        result=buildPath(result,component);
        if (!result.exists && dirName(result).exists) result=sibling(result);
    }
    return result;
}

struct AttachedMesh
{
    uint socket;
    Mesh mesh;
    Diffuse color, glow;
}

class ItemLook
{
    uint id;
    string stage;
    string[2] model;
    string cape;
    string[8] component;
    uint[3] groups;
    Diffuse[8] tiles;
    AttachedMesh[] attachments;
    Diffuse capeTexture;

    this(uint[3] groups) { this.groups=groups; }

    this(string root,uint displayId)
    {
        stage=absolutePath(root); id=displayId;
        auto file=loadFile(asset(stage,"DBFilesClient/ItemDisplayInfo.dbc"));
        enforce(span(file,0,4)==cast(Bytes)"WDBC" && number!uint(file,8)==25 && number!uint(file,12)==100,
                "Expected a build 12340 ItemDisplayInfo.dbc");
        auto count=number!uint(file,4);
        auto rows=span(file,20,ulong(count)*100);
        auto strings=span(file,20+rows.length,number!uint(file,16));
        Bytes record;
        foreach (i; 0..count) if (number!uint(rows,i*100UL)==id)
        {
            record=rows[i*100UL..i*100UL+100]; break;
        }
        enforce(record.length,"Display ID is missing from the staged DBC");
        string field(uint i)
        {
            auto start=number!uint(record,4*i);
            enforce(start<strings.length,"Invalid display string offset");
            auto text=cast(string)strings[start..$];
            auto end=text.indexOf('\0');
            enforce(end>=0,"Unterminated display string");
            auto name=text[0..end];
            enforce(!name.canFind('/') && !name.canFind('\\') && name!=".." && name!=".","Invalid asset basename");
            return name;
        }
        model=[field(1),field(2)];
        cape=field(3);
        foreach (i,ref name; component) name=field(15+cast(uint)i);
        foreach (i,ref group; groups) group=number!uint(record,28+4*i);
    }
}

Bytes attachmentRecord(Bytes model,uint slot)
{
    auto lookup=m2Array(model,0xf8,2);
    enforce(slot<lookup.length/2,"Character lacks attachment slot "~slot.to!string);
    auto index=number!ushort(lookup,2*slot);
    auto records=m2Array(model,0xf0,40);
    enforce(index<records.length/40,"Missing character attachment");
    return records[index*40..index*40+40];
}

private struct RigidPiece
{
    Weapon drawable;
    Vec3[] bind;
    ushort bone;
    Vec3 socket;
    bool[] crossings;
}

class ArmorScene
{
    string library;
    size_t race, sex;
    Bytes model;
    Vec3[] bind;
    private Bytes skin;
    size_t[] bodySections;
    Diffuse baseBodyTexture;
    private Influence[] weights;
    Weapon character, cloak;
    Motion motion;
    size_t animation;
    private RigidPiece[] pieces;
    private bool[] cloakCrossings;
    BodySurface surface;
    size_t crossingCount;
    string[] missing;
    ItemLook[slots.length] outfit;

    this(string root,size_t race,size_t sex,size_t anim,ItemLook[slots.length] outfit)
    {
        this.library=root; this.race=race; this.sex=sex; this.outfit=outfit;
        auto stem=modelStem(race,sex);
        auto file=asset(root,stem~".m2");
        model=loadFile(file);
        bind=referencePositions(model);
        skin=loadFile(asset(root,stem~"00.skin"));
        // Share the ordinary M2/SKIN triangle remap and UV loader with the weapon view.
        character=new Weapon(file,false,0,1);
        weights=influences(model,number!uint(model,0x2c));
        selectMotion(anim);
        cloak=new Weapon;
        cloak.positions=character.positions;
        cloak.uv=character.uv;
        buildEquipment();
    }

    Motion loadMotion(size_t index)
    {
        return new Motion(model,motionIds[index],(ushort id,ushort variation)
            => loadFile(asset(library,modelStem(race,sex)~format("%04d-%02d.anim",id,variation))));
    }

    void selectMotion(size_t index)
    {
        motion=loadMotion(index); animation=index;
    }

    private void attach(ItemLook item,string directory,string name,uint slot)
    {
        if (!name.length) return;
        try { loadAttachment(item, directory, name, slot); }
        catch (Exception e) { missing ~= e.msg; }
    }

    private void loadAttachment(ItemLook item,string directory,string name,uint slot)
    {
        auto path=asset(item.stage,buildPath("Item","ObjectComponents",directory,name~".m2"));
        enforce(path.exists,"Missing armor model "~name~".m2");
        addAttachment(new Weapon(path,false,0,1),slot);
    }

    private void addAttachment(Weapon drawable,uint slot)
    {
        auto row=attachmentRecord(model,slot);
        RigidPiece piece;
        piece.bone=number!ushort(row,4);
        enforce(piece.bone<motion.pose.length,"Invalid attachment bone");
        piece.socket=readPoint(row,8);
        piece.drawable=drawable;
        piece.bind=piece.drawable.positions.dup;
        piece.crossings.length=piece.drawable.triangles.length/3;
        pieces~=piece;
    }

    private void makeAtlas()
    {
        import std.algorithm : clamp, max;
        Diffuse[8][capeSlot] tiles;
        int scale=1;
        foreach (slot,item; outfit[0..capeSlot]) if (item)
        {
            foreach (i,name; item.component)
            {
                auto tex=item.tiles[i];
                if (!tex.loaded)
                {
                    if (!name.length) continue;
                    auto path=buildPath("Item","TextureComponents",regions[i].folder,name);
                    auto sexPath=asset(item.stage,path~(sex ? "_F.blp" : "_M.blp"));
                    auto file=sexPath.exists ? sexPath : asset(item.stage,path~"_U.blp");
                    if (!file.exists) { missing~=name~" ("~sexes[sex]~"/universal)"; continue; }
                    tex=Diffuse.fromBLP(loadFile(file));
                }
                tiles[slot][i]=tex;
                scale=max(scale,clamp(cast(int)tex.columns/regions[i].w,1,previewTexelScale));
            }
        }
        int size=256*scale;
        ubyte[] pixels=new ubyte[size*size*4];
        foreach (i; 0..size*size) pixels[4*i..4*i+4]=[164,151,137,255];
        foreach (ref slot; tiles)
        {
            foreach (i,ref tex; slot)
            {
                if (!tex.loaded) continue;
                auto region=regions[i].scaled(scale);
                foreach (y; 0..region.h) foreach (x; 0..region.w)
                {
                    auto src=tex.sample((x+0.5)/region.w,(y+0.5)/region.h);
                    auto at=((region.y+y)*size+region.x+x)*4;
                    foreach (j; 0..3) pixels[at+j]=cast(ubyte)((src[j]*src[3]+pixels[at+j]*(255-src[3])+127)/255);
                }
            }
        }
        character.texture=Diffuse.fromBLP(rawBLP(size,size,pixels));
        character.textured=true;
    }

    private void buildEquipment()
    {
        // Standard uncustomized body sections. Items select variants on this model.
        uint[19] groups;
        // Geoset 1 closes the scalp above the face on the base character.
        groups[0]=groups[4]=groups[5]=groups[8]=groups[9]=groups[13]=1;
        groups[7]=2; groups[17]=1;
        foreach (slot,item; outfit) if (item)
        {
            auto g=item.groups;
            switch (slot)
            {
            case 0: case 2:
                groups[8]=1+g[0];
                groups[10]=1+g[1];
                if (g[2]) groups[13]=1+g[2];
                break;
            case 1: groups[11]=1+g[0]; groups[9]=1+g[1]; groups[13]=1+g[2]; break;
            case 3: groups[5]=1+g[0]; break;
            case 4: groups[12]=2; break;
            case 5: groups[18]=1+g[0]; break;
            case 7: groups[4]=1+g[0]; if (g[0]) groups[8]=1; break;
            case capeSlot: groups[15]=1+g[0]; break;
            default: break;
            }
        }
        if (groups[13]>1) { groups[5]=1; groups[9]=1; }
        auto rows=skinArray(skin,28,48);
        auto allTriangles=character.triangles;
        character.triangles=null;
        foreach (i; 0..rows.length/48)
        {
            auto row=rows[48*i..$]; uint id=number!ushort(row,0),group=id/100;
            if (id!=0 && (group>=groups.length || !groups[group] || groups[group]!=id%100)) continue;
            uint first=number!ushort(row,8)+(uint(number!ushort(row,2))<<16);
            uint count=number!ushort(row,10);
            enforce(count%3==0 && ulong(first)+count<=allTriangles.length,"Invalid SKIN section");
            auto which=group==15 ? cloak : character;
            which.triangles~=allTriangles[first..first+count];
            if (which is character) bodySections~=i;
        }
        enforce(character.triangles.length,"No visible body sections");
        cloakCrossings.length=cloak.triangles.length/3;
        makeAtlas();
        baseBodyTexture=character.texture;
        foreach (slot,item; outfit) if (item)
        {
            try
            {
                foreach(ref attachment;item.attachments)
                {
                    auto drawable=new Weapon;
                    drawable.setMesh(attachment.mesh);
                    drawable.texture=attachment.color; drawable.textured=true;
                    drawable.emission=attachment.glow;
                    addAttachment(drawable,attachment.socket);
                }
                switch (slot)
                {
                case capeSlot:
                    if(item.capeTexture.loaded) { cloak.texture=item.capeTexture; cloak.textured=true; }
                    else cloak.setTexture(asset(item.stage,buildPath("Item","ObjectComponents","Cape",item.cape~".blp")));
                    break;
                case headSlot:
                    if (item.model[0].length) attach(item,"Head",stripExtension(item.model[0])~"_"~raceCodes[race]~(sex ? "F" : "M"),11);
                    break;
                case shoulderSlot:
                    attach(item,"Shoulder",stripExtension(item.model[0]),6);
                    attach(item,"Shoulder",stripExtension(item.model[1]),5);
                    break;
                case offhandSlot: attach(item,"Weapon",stripExtension(item.model[0]),2); break;
                case shieldSlot: attach(item,"Shield",stripExtension(item.model[0]),0); break;
                default: break;
                }
            }
            catch (Exception e) { missing~=e.msg; }
        }
        surface=new BodySurface(bind,character.triangles);
    }

    void previewBodyBake(ref Mesh garment, Bytes tex, const(size_t)[] regionIds, double reach)
    {
        import baking : bakeRegion;
        enum size=256*previewTexelScale;
        auto atlas=new ubyte[size*size*4];
        foreach(y;0..size) foreach(x;0..size)
        {
            auto at=4*(y*size+x);
            atlas[at..at+4]=baseBodyTexture.sample((x+0.5)/size,(y+0.5)/size)[];
        }
        foreach(id;regionIds)
        {
            auto region=regions[id].scaled(previewTexelScale);
            auto tile=Diffuse.fromBLP(bakeRegion(garment,tex,model,skin,regions[id],null,
                bodySections,null,reach,true,true,true,previewTexelScale));
            foreach(y;0..region.h) foreach(x;0..region.w)
            {
                auto p=tile.sample((x+0.5)/region.w,(y+0.5)/region.h);
                if (!p[3]) continue;
                auto at=4*((region.y+y)*size+region.x+x);
                atlas[at..at+4]=p[];
            }
        }
        character.texture=Diffuse.fromBLP(rawBLP(size,size,atlas));
    }

    void pose(uint time,bool check)
    {
        motion.evaluate(time);
        skinVertices(bind,weights,motion.pose,character.positions);
        crossingCount=0;
        if (check && (pieces.length || cloak.triangles.length))
            surface.update(character.positions,character.triangles);
        if (check) checkSurface(cloak,cloakCrossings);
        foreach (ref piece; pieces)
        {
            auto bone=motion.pose[piece.bone];
            foreach (i,p; piece.bind)
            {
                Vec3 local; local[]=p[]+piece.socket[];
                piece.drawable.positions[i]=bone.point(local);
            }
            if (check) checkSurface(piece.drawable,piece.crossings);
        }
    }

    private void checkSurface(Weapon part,bool[] flags)
    {
        foreach (i,ref hit; flags)
        {
            hit=surface.crosses(part.positions,part.triangles[i*3..i*3+3]);
            if (hit) ++crossingCount;
        }
    }

    void renderParts(scope void delegate(Weapon,uint) draw)
    {
        draw(character,0x8797a4);
        if (cloak.triangles.length) draw(cloak,0x8db7aa);
        foreach (ref piece; pieces) draw(piece.drawable,0xcba778);
    }

    void contacts(scope void delegate(Vec3,Vec3,Vec3) mark)
    {
        void report(Weapon part,bool[] flags)
        {
            foreach (i,hit; flags) if (hit)
            {
                auto idx=part.triangles[i*3..i*3+3];
                mark(part.positions[idx[0]],part.positions[idx[1]],part.positions[idx[2]]);
            }
        }
        report(cloak,cloakCrossings);
        foreach (ref piece; pieces) report(piece.drawable,piece.crossings);
    }
}
