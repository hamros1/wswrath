module outfit;

import armorscene, binaryio, bodyfit, diffuse, donors, equipmentart, fitting, itemcatalog, mesh, scene;
import std.algorithm : canFind, sort;
import std.exception : enforce;
import std.string : join;

// The browser keeps resolved pieces by equipment slot. A swap prepares only the
// changed piece. Race and sex changes resolve every piece for the new character.
class BrowserOutfit
{
    WildStarItems catalog;
    string characterLibrary;
    SourceItem[slots.length] worn;
    ArmorScene scene;
    private BodyTarget fitter;

    this(WildStarItems catalog,string characterLibrary)
    {
        this.catalog=catalog;
        this.characterLibrary=characterLibrary;
    }

    private Target targetOf(SourceItem item)
    {
        auto appearance=item.display in catalog.appearances;
        if(item.category!="Armor" || !appearance || !appearance.models.length) return Target.init;
        return targetFor(appearance.models[0].path,item.type);
    }

    string equipSet(string group,SourceItem selected,size_t race,size_t sex,DonorLibrary donors)
    {
        enforce(group.length,"Choose an armor set first.");
        auto rows=catalog.search("",true,"Armor",group);
        size_t[size_t] copies;
        rows=catalog.uniqueLooks(rows,copies);
        rows.sort!((a,b)=>catalog.items[a].id<catalog.items[b].id);
        SourceItem[slots.length] next;
        string[] skipped;
        foreach(i;rows)
        {
            auto item=catalog.items[i], target=targetOf(item);
            if(!target.slot) { skipped~=item.name; continue; }
            auto slot=armorSlot(target.name);
            if(!next[slot].id) next[slot]=item;
        }
        // Honor the exact colorway the user was inspecting if the set has alternatives.
        auto target=targetOf(selected);
        if(target.slot && selected.sets.canFind(group)) next[armorSlot(target.name)]=selected;
        apply(next,race,sex,donors);
        return skipped.length ? "Unrecognized armor slots: "~skipped.join(", ") : "";
    }

    void equipPiece(SourceItem item,size_t race,size_t sex,DonorLibrary donors)
    {
        auto target=targetOf(item);
        enforce(target.slot,"Choose a modeled armor piece to swap into the outfit.");
        auto next=worn;
        next[armorSlot(target.name)]=item;
        apply(next,race,sex,donors);
    }

    void changeCharacter(size_t race,size_t sex,DonorLibrary donors,bool refresh=false)
    {
        apply(worn,race,sex,donors,refresh);
    }

    private void apply(SourceItem[slots.length] next,size_t race,size_t sex,DonorLibrary donors,bool refresh=false)
    {
        ItemLook[slots.length] looks;
        bool same=!refresh && scene && scene.race==race && scene.sex==sex;
        if(same && next==worn) return;
        bool any;
        foreach(i,item;next)
        {
            if(!item.id) continue;
            any=true;
            if(same && worn[i].id==item.id) { looks[i]=scene.outfit[i]; continue; }
            try { looks[i]=resolve(item,race,sex,donors); }
            catch(Exception e) { throw new Exception(item.name~" — "~e.msg,e); }
        }
        enforce(any,"This set has no supported armor pieces.");
        auto candidate=new ArmorScene(characterLibrary,race,sex,scene ? scene.animation : 0,looks);
        enforce(!candidate.missing.length,candidate.missing.join(", "));
        candidate.pose(0,false);
        scene=candidate;
        worn=next;
    }

    private ItemLook resolve(SourceItem item,size_t race,size_t sex,DonorLibrary donors)
    {
        auto models=catalog.appearances[item.display].models;
        auto model=models[preferredVariant(models,races[race],sex!=0)];
        auto target=targetOf(item);
        bool painted=garmentRegions(target.slot).length!=0;
        auto art=prepare(catalog,item,model,painted);
        DonorMatch donor;
        if(donors && (painted || target.slot==14 || target.slot==16))
            donor=donors.choose(target,meshPositions(art.geo),raceCodes[race]~(sex ? "F" : "M"));
        auto look=new ItemLook(donor.groups);
        if(target.slot==16) { look.capeTexture=Diffuse(art.color); return look; }
        fitter.initialize(characterLibrary,race,sex,target,donor);
        if(painted)
        {
            fitter.bake(catalog,model,art,target,(size_t id,Bytes bytes) { look.tiles[id]=Diffuse.fromBLP(bytes); },previewTexelScale);
            return look;
        }
        auto color=Diffuse(art.color), glow=art.glow.length ? Diffuse(art.glow) : Diffuse.init;
        if(target.slot==3)
        {
            foreach(socket;[6u,5u])
                look.attachments~=AttachedMesh(socket,fitter.shoulderAt(catalog,model,art.geo,socket),color,glow);
        }
        else if(target.slot==1)
        {
            fitter.attach(catalog,model,art.geo,11);
            look.attachments~=AttachedMesh(11,art.geo,color,glow);
        }
        else if(target.slot==14)
        {
            enforce(donor.path.length,"No compatible shield donor in the Wrath client.");
            foreach(ref v;art.geo.vertices) { v.position=wrathAxes(v.position); v.normal=wrathAxes(v.normal); }
            fitRigid(art.geo,referencePositions(loadFile(donor.path)),null,false);
            look.attachments~=AttachedMesh(0,art.geo,color,glow);
        }
        else throw new Exception("Unsupported outfit slot "~target.name);
        return look;
    }
}
