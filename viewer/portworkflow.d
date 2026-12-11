// Headless batch export. Both the browser and terminal can start the same recipe.
module portworkflow;

import componentblp, equipmentart;
import armor, armorscene, attachments, baking, binaryio, bodyfit, diffuse, display, donorarchive, donors, equipment, fitting, itemcatalog, materials, mesh, mpq, scene, wrath;
import std.algorithm : any, canFind, endsWith, max, sort;
import std.conv : to;
import std.digest : toHexString;
import std.exception : enforce;
import std.file : exists, mkdir, mkdirRecurse, rmdirRecurse, write;
import std.format : format;
import std.getopt : getopt, config;
import std.json : JSONValue, toJSON, JSONOptions;
import std.path : absolutePath, baseName, buildPath, dirName, expandTilde, stripExtension;
import std.process : environment;
import std.stdio : writeln;
import std.string : join, split, toLower;

enum portHelp = "wswrath-viewer port --set='Heavy 005' | --item=28188 [--item=ID ...] --out=NEW_DIR [--variant=HuM] [--all-variants] [--type=Dagger] [--mesh=N --donor-m2=FILE --anchors=S0,S1,S2,D0,D1,D2] [--first-item=62000] [--first-display=66000] [--patch=DIR] [--wow-data=DIR] [--base-dbc=DIR] [--characters=DIR]";

private string[] writeGarment(ref BodyTarget body,WildStarItems catalog,SourceModel model,ref Artwork art,
                              Target target,string stage,string name)
{
    return body.bake(catalog,model,art,target,(size_t id,Bytes tile) {
        auto path=textureFile(stage,name,id,body.scene.sex ? "F" : "M");
        mkdirRecurse(dirName(path));
        saveNew(path,componentBLP(tile));
    },clientTexelScale);
}

private ubyte[] newItem(Bytes dbc,uint templateId,uint id,uint display)
{
    enforce(dbc.length>=20 && dbc[0..4]==cast(Bytes)"WDBC" && number!uint(dbc,8)==8 &&
        number!uint(dbc,12)==32,"Expected build-12340 Item.dbc");
    auto count=number!uint(dbc,4), end=20UL+32UL*count;
    enforce(end+number!uint(dbc,16)==dbc.length,"Invalid Item.dbc bounds");
    ubyte[] row;
    foreach(i;0..count)
    {
        auto record=span(dbc,20UL+32UL*i,32);
        auto old=number!uint(record,0);
        enforce(old!=id,"Item ID already exists: "~id.to!string);
        if(old==templateId) row=record.dup;
    }
    enforce(row.length,"Donor absent from base Item.dbc");
    put(row,0,id); put(row,20,display);
    auto output=dbc[0..cast(size_t)end].dup;
    output~=row; output~=dbc[cast(size_t)end..$]; put(output,4,count+1);
    return output;
}

void port(string[] args)
{
    string patch=environment.get("WSWRATH_PATCH",expandTilde("~/Downloads/Patch")), data=findWrathData(),
        base, outDir,group,variant="HuM",kind,library=defaultLibrary();
    uint firstItem=62000, firstDisplay=66000;
    bool allVariants,flipTip,flipFace;
    string manual,anchorText,sourceVariant,meshList;
    size_t[] meshIds;
    int meshOverride=-1;
    size_t[] anchors;
    uint[] ids;
    getopt(args,config.caseSensitive,"patch",&patch,"wow-data",&data,"base-dbc",&base,"out",&outDir,
        "all-variants",&allVariants,"flip-tip",&flipTip,"flip-face",&flipFace,"mesh",&meshOverride,"meshes",&meshList,"donor-m2",&manual,"anchors",&anchorText,"source-model",&sourceVariant,"set",&group,"item",&ids,"variant",&variant,"type",&kind,"characters",&library,"first-item",&firstItem,"first-display",&firstDisplay);
    enforce(args.length==1 && outDir.length && (group.length || ids.length) && firstDisplay && firstItem,portHelp);
    if(meshList.length) foreach(s;meshList.split(",")) meshIds~=s.to!size_t;
    enforce(!meshIds.length || meshOverride<0,"Choose --mesh or --meshes");
    if(meshIds.length || manual.length || anchorText.length || flipTip || flipFace || meshOverride>=0 || sourceVariant.length)
        enforce(!group.length && ids.length==1,"Per-model overrides require a single --item");
    if(anchorText.length)
    {
        foreach(s;anchorText.split(",")) anchors~=s.to!size_t;
        enforce(anchors.length==6,"Expected six landmark indices");
    }
    size_t race=races.length, sex;
    foreach(i,code;raceCodes) if(variant==code~"M" || variant==code~"F") { race=i; sex=variant[2]=='F'; }
    enforce(race<races.length,"Unknown Wrath race/sex suffix "~variant);
    auto catalog=new WildStarItems(patch);
    size_t[] selection;
    if(group.length)
    {
        foreach(name;catalog.sets) if(name.toLower==group.toLower) { group=name; break; }
        auto rows=catalog.search("",true,"Armor",group);
        size_t[size_t] copies;
        selection=catalog.uniqueLooks(rows,copies);
        enforce(selection.length,"No modeled armor pieces in set "~group);
    }
    foreach(id;ids)
    {
        bool found;
        foreach(i,ref item;catalog.items) if(item.id==id && id)
        { if(!selection.canFind(i)) selection~=i; found=true; break; }
        enforce(found,"No WildStar item "~id.to!string);
    }
    selection.sort!((a,b)=>catalog.items[a].id<catalog.items[b].id);
    enforce(selection.length<=uint.max-max(firstItem,firstDisplay)+1UL,"ID range overflow");
    auto donors=new DonorLibrary(data); scope(exit) donors.close();
    Bytes items,displays;
    if(base.length)
    {
        items=load(buildPath(base,"Item.dbc")); displays=load(buildPath(base,"ItemDisplayInfo.dbc"));
    }
    else
    {
        auto archives=new WrathArchives(data,true); scope(exit) archives.close();
        items=archives.read("DBFilesClient/Item.dbc"); displays=archives.read("DBFilesClient/ItemDisplayInfo.dbc");
    }
    enforce(items.length && displays.length,"Missing base Item.dbc or ItemDisplayInfo.dbc");
    enforce(!outDir.exists,"Output already exists: "~outDir);
    mkdir(outDir);
    scope(failure) rmdirRecurse(outDir);
    auto stage=buildPath(outDir,"stage"), db=buildPath(stage,"DBFilesClient");
    mkdirRecurse(db);
    JSONValue[] records;
    BodyTarget body;
    string sql="-- dMaNGOS world database. Run as a batch with stop-on-error.\nSTART TRANSACTION;\nCREATE TEMPORARY TABLE ws_port_item LIKE item_def;\nCREATE TEMPORARY TABLE ws_port_check (id INT PRIMARY KEY);\nINSERT INTO ws_port_check VALUES (1);\n";
    foreach(n,index;selection)
    {
        auto item=catalog.items[index];
        try
        {
            auto look=item.display in catalog.appearances;
            enforce(look && look.models.length,"No resolved source model");
            auto model=look.models[preferredVariant(look.models,races[race],sex!=0)];
            if(sourceVariant.length)
            {
                bool found;
                foreach(m;look.models) if(m.path==sourceVariant) { model=m; found=true; break; }
                enforce(found,"Source variant is absent from the item's display");
            }
            bool weapon=model.path.toLower.canFind("/weapon/");
            auto target=weapon && kind.length ? weaponTarget(model.path,kind) : targetFor(model.path,item.type);
            enforce(target.slot,"Unknown target slot for "~model.path);
            enforce(weapon || (!manual.length && !anchors.length && !flipTip && !flipFace && !meshIds.length && meshOverride<0),"Mesh and donor overrides apply to weapons");
            auto keys=garmentRegions(target.slot);
            auto art=prepare(catalog,item,model,keys.length!=0,meshOverride,meshIds);
            auto donor=donors.choose(target,meshPositions(art.geo),variant,model.path.toLower.canFind("raid"));
            enforce(donor.item,"No compatible Wrath donor for "~target.name);
            auto id=firstItem+cast(uint)n, displayId=firstDisplay+cast(uint)n;
            auto name="WS_"~id.to!string;
            items=newItem(items,donor.item,id,displayId);
            string icon;
            if(item.icon.length)
            {
                auto sourceIcon=catalog.read(item.icon);
                if(number!uint(sourceIcon,8)==number!uint(sourceIcon,12))
                {
                    icon=name;
                    auto folder=buildPath(stage,"Interface","Icons");
                    mkdirRecurse(folder); saveNew(buildPath(folder,icon~".blp"),textureToBLP(sourceIcon));
                }
            }
            string[] covered;
            string[] variants=[variant];
            if(keys.length)
            {
                body.initialize(library,race,sex,target,donor);
                covered=writeGarment(body,catalog,model,art,target,stage,name);
                if(allVariants)
                {
                    auto other=look.models[preferredVariant(look.models,races[race],!sex)];
                    auto otherArt=prepare(catalog,item,other,true);
                    body.initialize(library,race,!sex,target,donor);
                    auto otherKeys=writeGarment(body,catalog,other,otherArt,target,stage,name);
                    foreach(key;otherKeys) if(!covered.canFind(key)) covered~=key;
                    foreach(key;covered) foreach(suffix;["M","F"])
                    {
                        auto rid=regionIndex(key);
                        auto path=textureFile(stage,name,rid,suffix);
                        if(!path.exists)
                        {
                            auto region=regions[rid].scaled(clientTexelScale);
                            mkdirRecurse(dirName(path));
                            saveNew(path,componentBLP(rawBLP(region.w,region.h,new ubyte[4*region.w*region.h])));
                        }
                    }
                    variants~=raceCodes[race]~(sex ? "M" : "F");
                }
                string[uint] fields;
                if(icon.length) fields[5]=icon;
                foreach(j;0..8u) fields[15+j]="";
                foreach(key;covered) fields[15+cast(uint)regionIndex(key)]=name~"_"~key;
                displays=cloneDisplay(displays,donor.display,displayId,fields);
            }
            else
            {
                auto blp=textureToBLP(art.color);
                if(target.slot==3)
                {
                    foreach(side;0..2)
                    {
                        body.initialize(library,race,sex,target,donor);
                        auto piece=body.shoulderAt(catalog,model,art.geo,side ? 5 : 6);
                        saveEquipment(stage,"Shoulder",name~(side ? "R" : "L"),piece,blp,WeaponSockets.init,art.glow);
                    }
                    displays=addDisplay(displays,donor.display,displayId,name~"L",icon,name~"R");
                }
                else
                {
                    enforce(weapon || target.slot==1 || target.slot==14,"Unsupported rigid slot "~target.name);
                    auto refModel=load(manual.length ? manual : donor.path);
                    if(target.slot==1)
                    {
                        body.initialize(library,race,sex,target,donor);
                        body.attach(catalog,model,art.geo,11);
                    }
                    else if(weapon)
                        applyFit(art.geo,weaponAlignment(meshPositions(art.geo),referencePositions(refModel),anchors,flipTip,flipFace));
                    else
                    {
                        foreach(ref v;art.geo.vertices) { v.position=wrathAxes(v.position); v.normal=wrathAxes(v.normal); }
                        fitRigid(art.geo,referencePositions(refModel),anchors,false);
                    }
                    WeaponSockets sockets;
                    if(weapon) sockets=readWeaponSockets(refModel);
                    saveEquipment(stage,weapon ? "Weapon" : target.slot==1 ? "Head" : "Shield",
                        target.slot==1 ? name~"_"~variant : name,art.geo,blp,sockets,art.glow);
                    if(allVariants && target.slot==1)
                    {
                        foreach(r,code;raceCodes) foreach(g;0..2)
                        {
                            auto suffix=code~(g ? "F" : "M");
                            if(suffix==variant) continue;
                            auto other=look.models[preferredVariant(look.models,races[r],g!=0)];
                            auto otherArt=prepare(catalog,item,other,false);
                            auto refDonor=donors.choose(target,meshPositions(otherArt.geo),suffix);
                            enforce(refDonor.path.length,"No helmet donor for "~suffix);
                            body.initialize(library,r,g,target,refDonor);
                            body.attach(catalog,other,otherArt.geo,11);
                            saveEquipment(stage,"Head",name~"_"~suffix,otherArt.geo,textureToBLP(otherArt.color),WeaponSockets.init,otherArt.glow);
                            variants~=suffix;
                        }
                    }
                    displays=addDisplay(displays,donor.display,displayId,name,icon);
                }
            }
            JSONValue r;
            r["sourceItem"]=item.id; r["sourceName"]=item.name; r["sourceModel"]=model.path;
            r["item"]=id; r["display"]=displayId; r["donorItem"]=donor.item; r["donorDisplay"]=donor.display;
            if(manual.length) r["attachmentDonor"]=manual;
            if(anchors.length) r["anchors"]=anchors;
            if(flipTip) r["flipTip"]=true;
            if(flipFace) r["flipFace"]=true;
            r["variants"]=variants; r["icon"]=icon.length ? item.icon : "Wrath donor";
            r["slot"]=target.name; r["regions"]=covered; r["sourceSections"]=art.count; r["exportedSections"]=art.sections;
            records~=r;
            sql~=format("DELETE FROM ws_port_item;\nINSERT INTO ws_port_item SELECT * FROM item_def WHERE id=%s;\nINSERT INTO ws_port_check SELECT 1 WHERE ROW_COUNT() <> 1;\nUPDATE ws_port_item SET id=%s, display_id=%s, name=CONVERT(UNHEX('%s') USING utf8mb4);\nINSERT INTO item_def SELECT * FROM ws_port_item;\n",donor.item,id,displayId,toHexString(cast(const(ubyte)[])item.name));
            writeln(item.name," -> ",target.name," #",id," (display ",displayId,")");
        } catch(Exception e) { throw new Exception(format("%s (#%s): %s",item.name,item.id,e.msg),e); }
    }
    saveNew(buildPath(db,"Item.dbc"),items); saveNew(buildPath(db,"ItemDisplayInfo.dbc"),displays);
    saveNew(buildPath(outDir,"wswrath-port.MPQ"),packDirectory(stage));
    JSONValue manifest;
    manifest["variant"]=variant; manifest["set"]=group; manifest["pieces"]=records;
    write(buildPath(outDir,"manifest.json"),toJSON(manifest,true));
    write(buildPath(outDir,"realm.sql"),sql~"DROP TEMPORARY TABLE ws_port_item,ws_port_check;\nCOMMIT;\n");
    writeln("Staged ",records.length," pieces in ",absolutePath(outDir));
}
