module equipmentart;

import animation : readPoint, m2Array, Affine;
import motionfit;
import armor, armorscene, baking, binaryio, bodyfit, diffuse, donors, equipment, itemcatalog, materials, mesh;
import std.algorithm : canFind, endsWith;
import std.exception : enforce;
import std.path : stripExtension;
import std.string : toLower;

struct Artwork
{
    Mesh geo;
    Bytes color,glow;
    size_t[] sections;
    size_t count;
}

private Bytes layer(WildStarItems catalog,SourceModel model,string map)
{
    if (!map.length) return null;
    auto direct=catalog.matchFile(map);
    if(direct.length) return catalog.read(direct);
    auto parts=catalog.armorParts(model,map);
    return parts.length ? catalog.armorTexture(parts) : null;
}

Artwork prepare(WildStarItems catalog, SourceItem item, SourceModel model,bool body,int meshOverride=-1,size_t[] meshIds=null)
{
    Artwork art;
    auto bytes=catalog.read(model.path);
    auto paths=texturePaths(bytes);
    art.count=sectionCount(bytes);
    size_t best,largest;
    string[] materials;
    foreach(i;0..art.count)
    {
        auto mat=sectionTextures(bytes,i,paths);
        materials~=catalog.matchFile(mat.color);
        auto part=readMesh(bytes,i,1);
        if(part.indices.length>largest) { largest=part.indices.length; best=i; }
    }
    enforce(largest,"No exportable mesh");
    if(meshIds.length)
    {
        largest=0;
        foreach(i;meshIds) { auto m=readMesh(bytes,i,1); if(m.indices.length>largest) { largest=m.indices.length; best=i; } }
    }
    if(meshOverride>=0) { enforce(meshOverride<art.count,"Source mesh index out of range"); best=meshOverride; }
    string bound=model.color;
    auto primary=catalog.matchFile(model.armorMap);
    if(materials[best].length && (model.armorMap.length && materials[best]!=primary || !bound.length && !model.armorMap.length))
        bound=materials[best];
    bool armorAtlas=model.armorMap.length && (bound==primary || !bound.length);
    art.color=bound.length ? catalog.read(bound) : layer(catalog,model,model.armorMap);
    enforce(art.color.length,"Missing diffuse for "~model.path);
    uint[3] rows;
    auto preset=catalog.colorSets.get(item.colorSet ? item.colorSet : model.colorSet,[0u,0u,0u]);
    foreach(j,id;preset) if(id && (model.dyeChannels & (1u<<j)))
        foreach(r;catalog.dyes) if(r.id==id) { rows[j]=r.row; break; }
    if(armorAtlas && rows!=[0u,0u,0u])
    {
        auto mask=layer(catalog,model,model.dyeMap);
        if(mask.length) art.color=dyeTexture(Diffuse(art.color),Diffuse(mask),catalog.dyeRamp,rows);
    }
    auto mat=sectionTextures(bytes,best,paths);
    auto normal=armorAtlas ? layer(catalog,model,model.normalMap) : null;
    if(!normal.length && catalog.matchFile(mat.normal).length) normal=catalog.read(mat.normal);
    if(normal.length) art.color=bakeNormalDetail(Diffuse(art.color),Diffuse(normal));
    if(!body && materials[best].length)
    {
        auto stem=stripExtension(materials[best]).toLower;
        if(stem.endsWith("_color"))
        {
            stem=stem[0..$-6];
            string mask,grad;
            foreach(path;paths)
            {
                auto p=catalog.matchFile(path);
                if(p.toLower==stem~"_skinfx.tex") mask=p;
                if(p.toLower==stem~"_grad_ramp.tex") grad=p;
            }
            if(mask.length && grad.length) art.glow=glowTexture(Diffuse(catalog.read(mask)),Diffuse(catalog.read(grad)));
        }
    }
    if(meshIds.length) art.sections=meshIds;
    else foreach(i;0..art.count)
    {
        bool joinable=body || model.path.toLower.canFind("_head_") || model.path.toLower.canFind("/weapon/");
        if(i==best || meshOverride<0 && joinable && sectionTextures(bytes,i,paths)==mat)
            art.sections~=i;
    }
    art.geo=readBakeMeshes(bytes,art.sections);
    return art;
}

struct BodyTarget
{
    ArmorScene scene;
    BodyProfile profile;
    Bytes skin;
    BodyProfile[string] sources;

    private TaurenPlateFit[uint] plates;
    uint slot;
    uint[3] groups;
    void initialize(string library,size_t race,size_t sex,Target target,DonorMatch donor)
    {
        if(scene && scene.race==race && scene.sex==sex && target.slot==slot && donor.groups==groups) return;
        auto next=garmentScene(library,race,sex,target.slot,donor.groups);
        auto nextProfile=characterProfile(next);
        auto nextSkin=load(asset(library,modelStem(race,sex)~"00.skin"));
        if(!scene || scene.race!=race || scene.sex!=sex || scene.library!=library) plates=null;
        scene=next; profile=nextProfile; skin=nextSkin;
        slot=target.slot; groups=donor.groups;
    }

    BodyProfile source(WildStarItems catalog,SourceModel model)
    {
        auto bodyPath=referenceBody(catalog,model.path);
        enforce(bodyPath.length,"No reference body for "~model.path);
        if(bodyPath !in sources) sources[bodyPath]=sourceProfile(catalog,bodyPath);
        return sources[bodyPath];
    }

    // M3 armor is in character bind space. Wrath rigid items are socket-local.
    void attach(WildStarItems catalog,SourceModel model,ref Mesh mesh,uint socketId,bool mirror=false,bool characterSpace=false)
    {
        auto from=source(catalog,model);
        auto row=attachmentRecord(scene.model,socketId);
        auto socket=readPoint(row,8);
        auto bone=number!ushort(row,4);
        auto bones=m2Array(scene.model,0x2c,88);
        auto parent=number!short(bones,88UL*bone+8);
        scene.motion.evaluate(0);
        auto parentPose=parent>=0 ? scene.motion.pose[parent] : Affine.init;
        // Wrath adds an authored transform on the socket bone itself. Undo it
        // once on the fitted geometry, retaining the parent's skeletal motion.
        auto local=scene.motion.pose[bone].inverse().compose(parentPose);
        auto inverse=local.inverse();
        Vec3[] fitted;
        foreach(ref v;mesh.vertices)
        {
            if(mirror) { v.position[0] = -v.position[0]; v.normal[0] = -v.normal[0]; }
            auto p=fitArmor(v.position,from,profile,1,0,[0,0,0],slot,socket[1]>0);
            fitted~=p;
            v.normal=wrathAxes(v.normal);
        }
        auto clearance=chooseClearance(scene.surface,profile,fitted,mesh.indices,slot,socket[1]>0);
        foreach(i,ref v;mesh.vertices)
        {
            auto p=local.point(clearance.apply(fitted[i]));
            v.position[]=p[]-socket[];
            auto n=v.normal;
            foreach(j;0..3) v.normal[j]=inverse.m[0][j]*n[0]+inverse.m[1][j]*n[1]+inverse.m[2][j]*n[2];
            import std.math : sqrt;
            auto length=sqrt(v.normal[0]^^2+v.normal[1]^^2+v.normal[2]^^2);
            if(length>0) v.normal[]/=length;
        }
        if(mirror)
        {
            import std.algorithm : swap;
            for(size_t t=0;t<mesh.indices.length;t+=3) swap(mesh.indices[t+1],mesh.indices[t+2]);
        }
        if(taurenHeavyPlate(model.path,scene.race,slot))
        {
            if(socketId !in plates) plates[socketId]=new TaurenPlateFit(scene,socketId);
            plates[socketId].apply(mesh);
        }
        if(characterSpace)
        {
            foreach(ref v;mesh.vertices)
            {
                auto p=v.position;
                p[]+=socket[];
                v.position=inverse.point(p);
            }
        }

    }

    Mesh shoulderAt(WildStarItems catalog,SourceModel model,ref Mesh both,uint socketId,bool characterSpace=false)
    {
        auto socket=readPoint(attachmentRecord(scene.model,socketId),8);
        bool positive=socket[1]>0;
        auto piece=shoulder(both,positive);
        bool mirror=!piece.indices.length;
        if(mirror) piece=shoulder(both,!positive);
        attach(catalog,model,piece,socketId,mirror,characterSpace);
        return piece;
    }

    string[] bake(WildStarItems catalog,SourceModel model,ref Artwork art,Target target,
                  scope void delegate(size_t,Bytes) accept, int texelScale=1)
    {
        auto from=source(catalog,model);
        foreach(ref v;art.geo.vertices)
        {
            v.position=fitArmor(v.position,from,profile,1,0,[0,0,0],target.slot);
        }
        string[] covered;
        foreach(id;garmentRegions(target.slot))
        {
            auto key=regions[id].key;
            auto tile=bakeRegion(art.geo,art.color,scene.model,skin,regions[id],null,scene.bodySections,null,
                profile.height*0.065,true,true,true,texelScale);
            auto data=span(tile,number!uint(tile,20),number!uint(tile,84));
            bool visible;
            for(size_t p=3;p<data.length;p+=4) if(data[p]) { visible=true; break; }
            if(!visible) continue;
            accept(id,tile);
            covered~=key;
        }
        enforce(covered.length,"No body region received any texels from "~model.path);
        return covered;
    }
}

// Shoulder M3s can contain both pads in a single mesh. Separate the two sides
// in the character bind pose before fitting each to its own attachment model.
private Mesh shoulder(ref Mesh source,bool left)
{
    Mesh result;
    ushort[ushort] remap;
    for(size_t t=0;t<source.indices.length;t+=3)
    {
        auto tri=source.indices[t..t+3];
        float center=0;
        foreach(id;tri) center+=source.vertices[id].position[0];
        if((center>0)!=left) continue;
        foreach(id;tri)
        {
            if(id !in remap)
            {
                remap[id]=cast(ushort)result.vertices.length;
                result.vertices~=source.vertices[id];
            }
            result.indices~=remap[id];
        }
    }
    return result;
}
