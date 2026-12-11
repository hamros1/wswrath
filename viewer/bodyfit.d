// Map a race-specific WildStar bind pose to a Wrath character in the browser.
module bodyfit;

import armorscene, itemcatalog, mesh, scene;
import std.algorithm : clamp, min, max, sort;
import std.math : abs, sqrt, isFinite;
import animation : readPoint, influences, m2Array;
import binaryio;
import contact : BodySurface;
import std.path : baseName, stripExtension;
import std.string : split, toLower;

struct BodyProfile
{
    float height;
    float waist;
    Vec3[2] shoulders;
    Vec3 skullCenter;
    float skullSize;

    // Use central skull dimensions to keep long ears, horns and snouts from
    // setting the scale for the entire helmet.
    void measureSkull(Vec3[] points)
    {
        if(points.length < 8) return;
        Vec3 extent;
        foreach(axis; 0..3)
        {
            float[] values;
            foreach(p;points) values ~= p[axis];
            values.sort();
            auto lo=values[values.length/10], hi=values[(values.length-1)*9/10];
            skullCenter[axis]=(hi+lo)*0.5f;
            extent[axis]=hi-lo;
        }
        skullSize=(extent[0]+extent[1]+extent[2])/3;
    }

    BodyDepth depth, armDepth, legDepth;
    float[16] widths;

    this(Vec3[] vertices)
    {
        import std.exception : enforce;
        enforce(vertices.length > 0, "Empty reference body");
        float[] heights, leftRight;
        foreach (p; vertices) if (p[2] > 0) heights ~= p[2];
        enforce(heights.length, "Reference body has no upright geometry");
        heights.sort();
        height = heights[(heights.length-1)*98/100];
        foreach (i; 0 .. widths.length)
        {
            leftRight.length = 0;
            foreach (p; vertices)
                if (abs(p[2]/height-(i+0.5)/widths.length) < 0.075)
                    leftRight ~= abs(p[1]);
            leftRight.sort();
            widths[i] = leftRight.length ? leftRight[(leftRight.length-1)*95/100] : 0;
        }
    }

    // Left and right leg cross-sections, sampled from the actual triangle surface.
    // These track stance, toe length and calf width separately at each elevation.
    struct Slice { float[2] low, high; bool valid; }
    Slice[2][24] legs;
    float sole;
    Slice[2][16] arms;
    float[2] spanY = 0;

    void measureArms(Weapon body,bool isolated=false)
    {
        spanY[] = 0;
        if(isolated) armDepth=BodyDepth(body);
        foreach(id;body.triangles)
        {
            auto p=body.positions[id];
            if(isolated || (p[2]>height*0.35f && p[2]<height*0.93f))
                spanY[p[1]>0]=max(spanY[p[1]>0],abs(p[1]));
        }
        foreach(i,ref sides;arms) foreach(side,ref box;sides)
        {
            float y=spanY[side]*(0.40f+0.60f*(i+0.5f)/arms.length)*(side ? 1f : -1f);
            box.low[]=float.infinity; box.high[]=-float.infinity;
            for(size_t t=0;t<body.triangles.length;t+=3)
                foreach(j;0..3)
                {
                    auto a=body.positions[body.triangles[t+j]], b=body.positions[body.triangles[t+(j+1)%3]];
                    if((a[1]<=y)==(b[1]<=y)) continue;
                    float f=(y-a[1])/(b[1]-a[1]), z=a[2]+f*(b[2]-a[2]), x=a[0]+f*(b[0]-a[0]);
                    if(!isolated && (z<height*0.33f || z>height*0.94f)) continue;
                    box.low[0]=min(box.low[0],x); box.high[0]=max(box.high[0],x);
                    box.low[1]=min(box.low[1],z); box.high[1]=max(box.high[1],z);
                }
            box.valid=box.high[0]-box.low[0]>height*0.005f && box.high[1]-box.low[1]>height*0.005f;
        }
    }


    void measureLegs(Weapon body,bool isolated=false)
    {
        if(isolated) legDepth=BodyDepth(body);
        float[] floors;
        foreach(id;body.triangles)
        {
            auto p=body.positions[id];
            if(p[2] < height*0.15f && p[2] > -height*0.08f && abs(p[1])>height*0.035f)
                floors~=p[2];
        }
        if(!floors.length) return;
        floors.sort(); sole=floors[floors.length/100];
        foreach(i,ref sides;legs)
        {
            float z=sole+(i+0.5f)*height*0.48f/legs.length;
            foreach(ref box;sides) { box.low[]=float.infinity; box.high[]=-float.infinity; }
            for(size_t t=0;t<body.triangles.length;t+=3)
                foreach(j;0..3)
                {
                    auto a=body.positions[body.triangles[t+j]], b=body.positions[body.triangles[t+(j+1)%3]];
                    if((a[2]<=z)==(b[2]<=z)) continue;
                    float frac=(z-a[2])/(b[2]-a[2]);
                    float x=a[0]+frac*(b[0]-a[0]), y=a[1]+frac*(b[1]-a[1]);
                    if(abs(y)<height*0.015f || abs(y)>height*0.35f || x < -height*0.25f) continue;
                    auto box=&sides[y>0];
                    box.low[0]=min(box.low[0],x); box.high[0]=max(box.high[0],x);
                    box.low[1]=min(box.low[1],y); box.high[1]=max(box.high[1],y);
                }
            foreach(ref box;sides) box.valid=box.high[0]-box.low[0]>height*0.008f && box.high[1]-box.low[1]>height*0.008f;
        }
    }

    static Slice sample(const(Slice[2])[] slices,float normalized,bool side)
    {
        float at=clamp(normalized*slices.length-0.5f,0f,cast(float)slices.length-1);
        Slice a=slices[cast(size_t)at][side], b=slices[min(cast(size_t)at+1,slices.length-1)][side];
        if(!a.valid) return b;
        if(!b.valid) return a;
        auto t=at-cast(size_t)at;
        foreach(j;0..2) { a.low[j]+=(b.low[j]-a.low[j])*t; a.high[j]+=(b.high[j]-a.high[j])*t; }
        return a;
    }

    float width(float z) const
    {
        auto at = clamp(z/height*widths.length-0.5f, 0f, cast(float)(widths.length-1));
        auto lo = cast(size_t)at, frac = at-lo;
        return widths[lo]*(1-frac) + widths[lo+1 < widths.length ? lo+1 : lo]*frac;
    }
}

// Use the same character geosets the cloned Wrath display will select.
ArmorScene garmentScene(string library,size_t race,size_t sex,uint slot,uint[3] groups)
{
    ItemLook[slots.length] outfit;
    int index=-1;
    switch(slot)
    {
        case 5,20: index=2; break;
        case 6: index=5; break;
        case 7: index=1; break;
        case 8: index=3; break;
        case 9: index=6; break;
        case 10: index=7; break;
        default: break;
    }
    if(index>=0) outfit[index]=new ItemLook(groups);
    return new ArmorScene(library,race,sex,0,outfit);
}

BodyProfile characterProfile(ArmorScene scene)
{
    Vec3[] visible;
    foreach(id;scene.character.triangles) visible~=scene.bind[id];
    auto profile=BodyProfile(visible);
    auto bones=m2Array(scene.model,0x2c,88);
    int head=-1;
    foreach(i;0..bones.length/88)
    {
        auto row=bones[i*88..$], key=number!int(row,0);
        if(key==6) head=cast(int)i;
        if(key==5) profile.waist=readPoint(row,76)[2];
    }
    foreach(socket;[5u,6u])
    {
        auto p=readPoint(attachmentRecord(scene.model,socket),8);
        profile.shoulders[p[1]>0]=p;
    }
    if(head>=0)
    {
        // The socket follows the head, but its offset is authored separately
        // on every race. Measure the visible skin controlled by the head bone.
        bool[] skull=new bool[bones.length/88];
        foreach(i,ref member;skull)
        {
            int b=cast(int)i;
            for(size_t n=0;b>=0 && b<skull.length && n<skull.length;++n)
            {
                if(b==head) { member=true; break; }
                b=number!short(bones,b*88+8);
            }
        }
        auto weights=influences(scene.model,skull.length);
        Vec3[] points;
        auto used=new bool[scene.bind.length];
        foreach(id;scene.character.triangles)
        {
            if(used[id]) continue;
            used[id]=true;
            uint total;
            foreach(j,w;weights[id].weights) if(w && skull[weights[id].bones[j]]) total+=w;
            if(total>=128) points~=scene.bind[id];
        }
        profile.measureSkull(points);
    }
    profile.depth=BodyDepth(scene.character);
    // The Wrath character atlas separates arm and leg skin. Sampling only the
    // relevant triangles excludes hands at thigh height and tails behind boots.
    auto arms=new Weapon, legs=new Weapon;
    arms.positions=legs.positions=scene.bind;
    for(size_t t=0;t<scene.character.triangles.length;t+=3)
    {
        auto tri=scene.character.triangles[t..t+3];
        float u=0,v=0;
        foreach(id;tri) { u+=scene.character.uv[id][0]/3; v+=scene.character.uv[id][1]/3; }
        if(u<0.5f && v<160f/256) arms.triangles~=tri;
        if(u>=0.5f && v>=96f/256) legs.triangles~=tri;
    }
    profile.measureLegs(legs.triangles.length ? legs : scene.character,legs.triangles.length!=0);
    profile.measureArms(arms.triangles.length ? arms : scene.character,arms.triangles.length!=0);
    return profile;
}

size_t[] garmentRegions(uint slot)
{
    switch(slot)
    {
        case 5,20: return [0,1,3,4];
        case 6: return [4];
        case 7: return [5,6];
        case 8: return [6,7];
        case 9: return [1];
        case 10: return [1,2];
        default: return null;
    }
}

Vec3 wrathAxes(Vec3 p) { return [-p[1],p[0],p[2]]; }

string referenceBody(WildStarItems catalog, string path)
{
    auto pieces = stripExtension(baseName(path)).toLower.split("_");
    if (pieces.length < 3) return "";
    auto race = pieces[$-2], sex = pieces[$-1];
    if (sex != "m" && sex != "f") return "";
    return catalog.matchFile("Art/Character/"~race~"/"~(sex=="f" ? "Female/" : "Male/")~race~"_"~sex~".m3");
}

BodyProfile sourceProfile(WildStarItems catalog, string path)
{
    auto bytes = catalog.read(path);
    import std.exception : enforce;
    auto model=new Weapon;
    auto bones=m3BindBones(bytes);
    enum Part { other, head, arm, leg }
    auto part=new Part[bones.length];
    Vec3 headJoint;
    foreach(i,b;bones)
    {
        if(b.key==73)
        {
            part[i]=Part.head;
            headJoint=[b.position[2],b.position[0],b.position[1]];
        }
        if(b.key==12 || b.key==38) part[i]=Part.arm;
        if(b.key==126 || b.key==127)
        {
            auto knee=b.parent;
            if(knee>=0 && knee<bones.length)
            {
                auto thigh=bones[knee].parent;
                if(thigh>=0 && thigh<bones.length) part[thigh]=Part.leg;
            }
        }
    }
    foreach(i,ref region;part)
    {
        int p=cast(int)i;
        for(size_t n=0;p>=0 && p<bones.length && n<bones.length;++n)
        {
            if(part[p]!=Part.other) { region=part[p]; break; }
            p=bones[p].parent;
        }
    }
    auto arms=new Weapon, legs=new Weapon;
    Vec3[] headSkin, skull;
    foreach (i; 0..sectionCount(bytes))
    {
        auto mesh=readMesh(bytes,i,1);
        // Some source bodies include hanging tail alternatives well below the soles.
        // They are decorative geometry and distort the leg reference for fitted armor.
        float low=0,high=0;
        foreach(v;mesh.vertices) { low=min(low,v.position[2]); high=max(high,v.position[2]); }
        if(low < -0.2f && high > 0) continue;
        auto start=model.positions.length;
        enforce(start+mesh.vertices.length <= ushort.max,"Reference body exceeds index range");
        auto skin=dominantBones(bytes,i);
        Part region(ushort id) {
            if(id>=skin.length || skin[id]<0 || skin[id]>=part.length) return Part.other;
            return part[skin[id]];
        }
        auto firstHead=headSkin.length;
        Vec3 lowHead=float.infinity, highHead=-float.infinity;
        foreach(j,v;mesh.vertices)
        {
            auto p=wrathAxes(v.position);
            model.positions~=p;
            if(region(cast(ushort)j)==Part.head)
            {
                headSkin~=p;
                foreach(axis;0..3)
                {
                    lowHead[axis]=min(lowHead[axis],p[axis]);
                    highHead[axis]=max(highHead[axis],p[axis]);
                }
            }
        }
        // Ears and crests are animated by the head as well. The skull sections
        // cross the center line and enclose the head joint in the bind pose.
        float tolerance=headJoint[2]*0.015f;
        if(lowHead[1]<headJoint[1] && highHead[1]>headJoint[1] &&
           lowHead[0]<=headJoint[0]+tolerance && highHead[0]>=headJoint[0]-tolerance &&
           lowHead[2]<=headJoint[2]+tolerance && highHead[2]>=headJoint[2]-tolerance)
            skull~=headSkin[firstHead..$];
        for(size_t t=0;t<mesh.indices.length;t+=3)
        {
            auto tri=mesh.indices[t..t+3];
            auto a=region(tri[0]), b=region(tri[1]), c=region(tri[2]);
            auto label=a==b || a==c ? a : b==c ? b : Part.other;
            auto limb=label==Part.arm ? arms : label==Part.leg ? legs : null;
            if(limb) foreach(id;tri) limb.triangles~=cast(ushort)(start+id);
        }
        foreach(index;mesh.indices) model.triangles~=cast(ushort)(start+index);
    }
    auto profile=BodyProfile(model.positions);
    profile.measureSkull(skull.length>=8 ? skull : headSkin);
    foreach(i,b; bones)
    {
        // Key 1 is the base of the spine, including rigs with a zero root pivot. Follow each
        // wrist's parent chain to the upper arm immediately below its clavicle.
        Vec3 p=[b.position[2],b.position[0],b.position[1]];
        if(b.key==1 && p[2]>profile.height*0.1f) profile.waist=p[2];
        if(b.key!=124 && b.key!=125) continue;
        auto child=i;
        for(size_t n=0;n<bones.length;++n)
        {
            auto parent=bones[child].parent;
            if(parent<0 || parent>=bones.length) break;
            if(bones[parent].key==12 || bones[parent].key==38)
            {
                auto joint=bones[child].position;
                Vec3 anchor=[joint[2],joint[0],joint[1]];
                // Locate the top of the deltoid above the joint, corresponding
                // to the Wrath pauldron socket on the surface of the shoulder.
                float[] tops;
                foreach(v;model.positions)
                    if(abs(v[1]-anchor[1])<profile.height*0.045f &&
                       abs(v[0]-anchor[0])<profile.height*0.08f &&
                       abs(v[2]-anchor[2])<profile.height*0.09f)
                        tops~=v[2];
                tops.sort();
                if(tops.length) anchor[2]=tops[(tops.length-1)*9/10];
                profile.shoulders[anchor[1]>0]=anchor;
                break;
            }
            child=parent;
        }
    }
    profile.depth=BodyDepth(model);
    arms.positions=legs.positions=model.positions;
    profile.measureLegs(legs.triangles.length ? legs : model,legs.triangles.length!=0);
    profile.measureArms(arms.triangles.length ? arms : model,arms.triangles.length!=0);
    return profile;
}

// Keep each rigid component in one coordinate frame. A vertex-wise skin
// clearance would pinch a helmet at the temples and fold a pad around an arm.
Vec3 fitArmor(Vec3 source, const ref BodyProfile from, const ref BodyProfile to,
              float adjustment, float lift, Vec3 pivot, uint slot, int shoulderSide=-1)
{
    if(slot!=1 && slot!=3)
    {
        auto p=fitToBody(source,from,to,adjustment,lift,pivot,slot);
        if((slot==7 || slot==8) && to.legDepth.available)
            to.legDepth.clearBody(p,to.height*0.012f);
        else if((slot==9 || slot==10) && to.armDepth.available)
            to.armDepth.clearBody(p,to.height*0.012f);
        else to.depth.clearBody(p,to.height*0.012f);
        return p;
    }
    auto p=wrathAxes(source);
    float scale=to.height/from.height;
    bool side=shoulderSide<0 ? p[1]>0 : shoulderSide!=0;
    Vec3 a=from.skullCenter, b=to.skullCenter;
    if(slot==3)
    {
        a=from.shoulders[side]; b=to.shoulders[side];
        float width=from.shoulders[1][1]-from.shoulders[0][1];
        float targetWidth=to.shoulders[1][1]-to.shoulders[0][1];
        if(width>0 && targetWidth>0)
            scale=sqrt(scale*clamp(targetWidth/width,scale*0.5f,scale*2f));
    }
    else if(from.skullSize>0 && to.skullSize>0)
        scale=to.skullSize/from.skullSize;

    if(a[2].isFinite && b[2].isFinite) p[] = b[]+(p[]-a[])*scale;
    else p[] *= scale;
    p[]=pivot[]+(p[]-pivot[])*adjustment;
    p[2]+=lift*to.height;
    return p;
}

// A small rigid correction is shared by every vertex on a pad or helmet.
struct RigidClearance
{
    Vec3 center=0, offset=0;
    float scale=1;

    Vec3 apply(Vec3 p) const
    {
        p[]=center[]+(p[]-center[])*scale+offset[];
        return p;
    }
}

RigidClearance chooseClearance(BodySurface body,const ref BodyProfile profile,
                               const(Vec3)[] fitted,const(ushort)[] triangles,uint slot,bool side)
{
    RigidClearance best;
    if(!triangles.length) return best;
    best.center=slot==1 ? profile.skullCenter : profile.shoulders[side];
    if(!best.center[2].isFinite) return RigidClearance.init;
    auto points=new Vec3[fitted.length];
    size_t contacts(RigidClearance correction)
    {
        foreach(i,p;fitted) points[i]=correction.apply(p);
        size_t hits;
        for(size_t t=0;t<triangles.length;t+=3)
            if(body.crosses(points,triangles[t..t+3])) ++hits;
        return hits;
    }
    auto baseline=contacts(best);
    if(!baseline) return best;
    float score=baseline;
    // Limit movement to the immediate vicinity of the socket. Prefer the
    // original alignment if an adjustment only removes incidental contact.
    foreach(outward;0..3) foreach(up;0..3)
    {
        if(!outward && !up) continue;
        RigidClearance trial;
        trial.center=best.center;
        if(slot==1) trial.scale=1+0.06f*outward;
        else trial.offset[1]=(side ? 1f : -1f)*profile.height*0.010f*outward;
        trial.offset[2]=profile.height*0.008f*up;
        auto cost=contacts(trial)+(outward+up)*max(1f,baseline*0.035f);
        if(cost<score) { score=cost; best=trial; }
    }
    return best;
}

private float garmentHeight(float z,const ref BodyProfile from,const ref BodyProfile to)
{
    // Match the sole, waistband and shoulder line independently. Short-legged
    // characters otherwise get kneepads on their thighs and belts on the ribs.
    float top=(from.shoulders[0][2]+from.shoulders[1][2])*0.5f;
    float dstTop=(to.shoulders[0][2]+to.shoulders[1][2])*0.5f;
    if(!(from.waist>from.sole && to.waist>to.sole && top>from.waist && dstTop>to.waist))
        return z*to.height/from.height;
    if(z<=from.waist)
        return to.sole+(z-from.sole)*(to.waist-to.sole)/(from.waist-from.sole);
    return to.waist+(z-from.waist)*(dstTop-to.waist)/(top-from.waist);
}

Vec3 fitToBody(Vec3 source, const ref BodyProfile from, const ref BodyProfile to,
               float adjustment, float lift, Vec3 pivot, uint slot=0)
{
    auto p = wrathAxes(source);
    float scale = to.height/from.height;
    float targetZ=garmentHeight(p[2],from,to);
    float srcWidth = from.width(p[2])*scale, dstWidth = to.width(targetZ);
    float widthScale = srcWidth>0 && dstWidth>0 ? clamp(dstWidth/srcWidth,0.65f,1.55f) : 1f;
    auto original=p;
    p[0] *= scale;
    p[1] *= scale*widthScale;
    p[2] = targetZ;
    float nearA,farA,nearB,farB;
    bool leg=slot==7 || slot==8, arm=slot==9 || slot==10;
    auto srcDepth=leg && from.legDepth.available ? &from.legDepth :
                  arm && from.armDepth.available ? &from.armDepth : &from.depth;
    auto dstDepth=leg && to.legDepth.available ? &to.legDepth :
                  arm && to.armDepth.available ? &to.armDepth : &to.depth;
    if (srcDepth.range(original,nearA,farA) && dstDepth.range(p,nearB,farB) && nearA-farA>from.height*0.015f)
    {
        // Preserve the item's distance from the local skin on hunched or broad races.
        float ratio=clamp((nearB-farB)/(nearA-farA),scale*0.5f,scale*2.5f);
        p[0]=(nearB+farB)*0.5f + (original[0]-(nearA+farA)*0.5f)*ratio;
    }
    if(slot==7 || slot==8)
    {
        auto level=(original[2]-from.sole)/from.height;
        auto dstLevel=(targetZ-to.sole)/to.height;
        auto a=BodyProfile.sample(from.legs,level/0.48f,original[1]>0), b=BodyProfile.sample(to.legs,dstLevel/0.48f,original[1]>0);
        if(a.valid && b.valid && level<0.48f)
        {
            auto blend=clamp((0.48f-level)/0.10f,0f,1f);
            foreach(j;0..2)
            {
                auto src=a.high[j]-a.low[j], dst=b.high[j]-b.low[j];
                auto local=(b.low[j]+b.high[j])*0.5f+(original[j]-(a.low[j]+a.high[j])*0.5f)*clamp(dst/src,scale*0.4f,scale*2.8f);
                p[j]+=(local-p[j])*blend;
            }
        }
    }
    if(slot==5 || slot==20 || slot==9 || slot==10)
    {
        bool side=original[1]>0;
        if(from.spanY[side]>0 && to.spanY[side]>0)
        {
            auto lateral=abs(original[1])/from.spanY[side], at=(lateral-0.40f)/0.60f;
            auto a=BodyProfile.sample(from.arms,at,side), b=BodyProfile.sample(to.arms,at,side);
            if(a.valid && b.valid && lateral>0.45f &&
               original[2]>=a.low[1]-from.height*0.08f && original[2]<=a.high[1]+from.height*0.08f)
            {
                auto blend=clamp((lateral-0.45f)/0.18f,0f,1f);
                p[1]+=(original[1]*to.spanY[side]/from.spanY[side]-p[1])*blend;
                foreach(j,axis;[0,2])
                {
                    auto ratio=clamp((b.high[j]-b.low[j])/(a.high[j]-a.low[j]),scale*0.4f,scale*2.8f);
                    auto local=(b.low[j]+b.high[j])*0.5f+(original[axis]-(a.low[j]+a.high[j])*0.5f)*ratio;
                    p[axis]+=(local-p[axis])*blend;
                }
            }
        }
    }
    foreach (j;0..3) p[j] = pivot[j]+(p[j]-pivot[j])*adjustment;
    p[2] += lift*to.height;
    return p;
}

// Rasterize the visible bind-pose body along its front/back axis once per race.
// Keep distinct silhouettes at each lateral position, including the two arms.
struct BodyDepth
{
    enum resolution=256;
    private float[] front, back;
    private float yMin,zMin,yScale,zScale;

    this(Weapon body)
    {
        import std.algorithm : min;
        import std.math : floor, ceil;
        float yMax=-float.infinity,zMax=-float.infinity;
        yMin=zMin=float.infinity;
        foreach(id;body.triangles)
        {
            auto p=body.positions[id];
            yMin=min(yMin,p[1]); yMax=max(yMax,p[1]);
            zMin=min(zMin,p[2]); zMax=max(zMax,p[2]);
        }
        yScale=(resolution-1)/(yMax-yMin); zScale=(resolution-1)/(zMax-zMin);
        front=new float[resolution*resolution]; back=new float[front.length];
        front[]=-float.infinity; back[]=float.infinity;
        for(size_t i=0;i<body.triangles.length;i+=3)
        {
            Vec3[3] p;
            foreach(j;0..3)
            {
                p[j]=body.positions[body.triangles[i+j]];
                p[j][1]=(p[j][1]-yMin)*yScale; p[j][2]=(p[j][2]-zMin)*zScale;
            }
            auto a=p[0], b=p[1], c=p[2];
            float det=(b[1]-a[1])*(c[2]-a[2])-(c[1]-a[1])*(b[2]-a[2]);
            if (abs(det)<1e-6) continue;
            int y0=cast(int)ceil(min(a[1],b[1],c[1])), y1=cast(int)floor(max(a[1],b[1],c[1]));
            int z0=cast(int)ceil(min(a[2],b[2],c[2])), z1=cast(int)floor(max(a[2],b[2],c[2]));
            foreach(z;max(0,z0)..min(resolution,z1+1)) foreach(y;max(0,y0)..min(resolution,y1+1))
            {
                float u=((y-a[1])*(c[2]-a[2])-(z-a[2])*(c[1]-a[1]))/det;
                float v=((b[1]-a[1])*(z-a[2])-(b[2]-a[2])*(y-a[1]))/det;
                if(u<0 || v<0 || u+v>1) continue;
                auto depth=a[0]+u*(b[0]-a[0])+v*(c[0]-a[0]);
                auto index=z*resolution+y;
                front[index]=max(front[index],depth); back[index]=min(back[index],depth);
            }
        }
    }

    bool available() const { return front.length!=0; }

    bool range(Vec3 p, out float near, out float far) const
    {
        import std.math : round;
        if(!available) return false;
        auto y=cast(int)round((p[1]-yMin)*yScale), z=cast(int)round((p[2]-zMin)*zScale);
        if(y<0 || z<0 || y>=resolution || z>=resolution) return false;
        auto i=z*resolution+y;
        near=front[i]; far=back[i]; return near>far;
    }

    void clearBody(ref Vec3 p, float margin) const
    {
        float near, far;
        if(!range(p,near,far) || p[0]>=near+margin || p[0]<=far-margin) return;
        p[0]=p[0]>(near+far)*0.5f ? near+margin : far-margin;
    }
}
