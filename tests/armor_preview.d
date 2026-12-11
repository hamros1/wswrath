module armor_preview;

import bodyfit;
import animation, armorscene, binaryio, contact, mesh;
import std.math : abs, isFinite;

void testLimbFits()
{
    BodyProfile from,to;
    from.height=to.height=2;
    from.sole=to.sole=0;
    from.widths[]=0.3f; to.widths[]=0.3f;
    // The target has a wider stance and longer toes at the same body height.
    foreach(j;0..from.legs.length) foreach(side;0..2)
    {
        float sign=side ? 1f : -1f;
        from.legs[j][side]=BodyProfile.Slice([-0.10f,0.10f*sign-0.05f],[0.20f,0.10f*sign+0.05f],true);
        to.legs[j][side]=BodyProfile.Slice([-0.10f,0.25f*sign-0.07f],[0.32f,0.25f*sign+0.07f],true);
    }
    foreach(sign;[-1f,1f])
    {
        auto toe=fitToBody([sign*0.10f,-0.20f,0.05f],from,to,1,0,[0,0,0],8);
        assert(abs(toe[0]-0.32f)<0.001f && abs(toe[1]-sign*0.25f)<0.001f);
    }
    // A lower hand must follow the target arm even when both bodies have the same height.
    from.spanY[] = 1f; to.spanY[] = 0.8f;
    foreach(j;0..from.arms.length) foreach(side;0..2)
    {
        from.arms[j][side]=BodyProfile.Slice([-0.05f,1f],[0.05f,1.15f],true);
        to.arms[j][side]=BodyProfile.Slice([-0.05f,0.8f],[0.05f,0.95f],true);
    }
    auto glove=fitToBody([0.95f,0,1.08f],from,to,1,0,[0,0,0],10);
    assert(abs(glove[1]-0.76f)<0.001f && abs(glove[2]-0.88f)<0.001f);
}

void testMeasuredArmorFit()
{
    import scene : Weapon;
    auto arms=new Weapon;
    // The span must be measured from geometry on both sides, starting with
    // an ordinary default-initialized BodyProfile as the browser does.
    arms.positions=[[-0.05f,-0.8f,1f],[0.05f,-0.8f,1f],[0f,-0.4f,1.3f],
                    [-0.05f,0.8f,1f],[0.05f,0.8f,1f],[0f,0.4f,1.3f]];
    arms.triangles=[0,1,2,3,4,5];
    BodyProfile from,to;
    from.height=2;
    from.measureArms(arms);
    assert(from.spanY==[0.8f,0.8f]);
    to.height=1;
    from.waist=1; to.waist=0.35f;
    from.sole=to.sole=0;
    from.shoulders=[[-0.1f,-0.3f,1.6f],[-0.1f,0.3f,1.6f]];
    to.shoulders=[[0.1f,-0.2f,0.7f],[0.1f,0.2f,0.7f]];
    auto belt=fitArmor([0,0,1],from,to,1,0,[0,0,0],6);
    assert(abs(belt[2]-to.waist)<1e-5);
    from.skullCenter=[0,0,1.9f]; to.skullCenter=[0.1f,0.02f,0.85f];
    from.skullSize=to.skullSize=0.2f;
    auto brow=fitArmor([0,-0.1f,1.9f],from,to,1,0,[0,0,0],1);
    auto crown=fitArmor([0,0,2.0f],from,to,1,0,[0,0,0],1);
    assert(abs(brow[0]-0.2f)<1e-5 && abs(crown[2]-0.95f)<1e-5);
    foreach(side;0..2)
    {
        auto a=from.shoulders[side];
        auto pad=fitArmor([a[1],-a[0],a[2]],from,to,1,0,[0,0,0],3);
        foreach(axis;0..3) assert(abs(pad[axis]-to.shoulders[side][axis])<1e-5);
    }
    // A close-fitting right pad penetrates the flat outside of the shoulder.
    // The correction should clear both faces while preserving the rigid shape.
    Vec3[] skin=[[-1,0.2f,0],[1,0.2f,0],[0,0.2f,2]];
    ushort[] triangle=[0,1,2];
    auto surface=new BodySurface(skin,triangle);
    Vec3[] pad=[[-0.1f,0.195f,0.7f],[0.1f,0.22f,0.7f],[0,0.22f,0.8f],
                [0.1f,0.195f,0.8f]];
    ushort[] pads=[0,1,2,1,2,3];
    assert(surface.crosses(pad,pads[0..3]));
    auto correction=chooseClearance(surface,to,pad,pads,3,true);
    assert(correction.scale==1 && correction.offset[1]>0 && correction.offset[1]<=0.02f);
    foreach(ref p;pad) p=correction.apply(p);
    assert(!surface.crosses(pad,pads[0..3]) && !surface.crosses(pad,pads[3..6]));

}

void testSkinning()
{
    auto file = new ubyte[0x100];
    auto sequence = arrayBlock(file, 0x1c, 1, 64);
    put(file, sequence + 4, 1000u);
    put(file, sequence + 12, 0x20u);
    auto bones = arrayBlock(file, 0x2c, 2, 88);
    put(file, bones + 8, cast(short)-1);
    put(file, bones + 88 + 76, 1f); // child pivots around X = 1
    foreach (i; 0 .. 2) foreach (track; [16, 36, 56])
        put(file, bones + 88*i + track + 2, cast(short)-1);

    size_t makeKeys(size_t track, int stride)
    {
        put(file, track, cast(ushort)1);
        auto times = arrayBlock(file, track + 4, 1, 8);
        auto values = arrayBlock(file, track + 12, 1, 8);
        auto keys = arrayBlock(file, times, 2, 4);
        put(file, keys + 4, 1000u);
        return arrayBlock(file, values, 2, stride);
    }
    auto translation = makeKeys(bones + 16, 12);
    put(file, translation + 12, 2f);
    auto rotation = makeKeys(bones + 88 + 36, 8);
    short[8] rotations = [32767,32767,32767,-1, 32767,32767,-1,32767];
    foreach (i, packed; rotations) put(file, rotation + i*2, packed);

    auto motion = new Motion(file, 0, null);
    motion.evaluate(500);
    Vec3[] bind = [[2,0,0]];
    auto posed = new Vec3[1];
    Influence[] skin = [Influence([128,127,0,0], [0,1,0,0])];
    skinVertices(bind, skin, motion.pose, posed);
    assert(abs(posed[0][0] - (2f + 128f/255)) < 0.0001);
    assert(abs(posed[0][1] - 127f/255) < 0.0001);
    assert(abs(posed[0][2]) < 0.0001);
    motion.evaluate(1000);
    skinVertices(bind, skin, motion.pose, posed);
    assert(posed == bind);
}

void testCrossings()
{
    Vec3[] body = [[0,0,0], [0,1,0], [1,0,0]];
    ushort[] triangle = [0,1,2];
    Vec3[] equipment = [[0.25,0.25,-1], [0.25,0.25,1], [1,1,1]];
    // Multiple leaves exercise the refitted internal bounding boxes too.
    ushort[] faces;
    foreach (i; 0 .. 12) faces ~= triangle;
    auto surface = new BodySurface(body, faces);
    assert(surface.crosses(equipment, triangle));
    assert(!surface.crosses(body, triangle));
    foreach (ref p; body) p[2] += 2;
    surface.update(body, faces);
    assert(!surface.crosses(equipment, triangle));
}

void testClientLibrary(string root)
{
    ItemLook[slots.length] outfit;
    foreach (r; 0 .. races.length) foreach (s; 0 .. sexes.length)
    {
        auto scene = new ArmorScene(root, r, s, 0, outfit);
        auto fit=characterProfile(scene);
        assert(fit.waist>fit.sole && fit.skullSize>0 && fit.skullCenter[2].isFinite);
        foreach(side;0..2)
        {
            assert(fit.spanY[side]>0 && fit.shoulders[side][2]>fit.waist);
            assert(fit.legs[5][side].valid && fit.arms[10][side].valid);
        }
        foreach (clip; 0 .. motionIds.length)
        {
            scene.selectMotion(clip);
            scene.pose(0, false);
            auto first = scene.character.positions.dup;
            scene.pose(scene.motion.duration / 3, false);
            double distance = 0;
            foreach (i, point; scene.character.positions) foreach (axis, v; point)
            {
                assert(v.isFinite && abs(v) < 20);
                distance += abs(v - first[i][axis]);
            }
            assert(distance > 0.1);
        }
    }
}

void testStagedOutfit(string library, string stage)
{
    ItemLook[slots.length] outfit;
    outfit[armorSlot("chest")] = new ItemLook(stage, 41);
    outfit[capeSlot] = new ItemLook(stage, 42);
    auto male = new ArmorScene(library, 0, 0, 1, outfit);
    assert(!male.missing.length && male.cloak.textured && male.cloak.triangles.length);
    assert(male.character.texture.columns == 512 && male.character.texture.rows == 512);
    assert(male.character.texture.sample(0.6, 0.1) != male.character.texture.sample(0.2, 0.1));
    male.pose(0, true);
    male.pose(300, true);
    assert(male.character.positions is male.cloak.positions);
    auto female = new ArmorScene(library, 1, 1, 1, outfit);
    assert(female.missing.length == 1 && female.cloak.textured);
    assert(female.character.texture.sample(0.6, 0.1) == female.character.texture.sample(0.2, 0.1));
}

void testBrowserOutfit(string library,string patch)
{
    import donors : DonorLibrary, DonorMatch, targetFor;
    import donorarchive, itemcatalog, outfit;
    import std.algorithm : count;
    import std.exception : assertThrown;
    auto catalog=new WildStarItems(patch);
    auto wardrobe=new BrowserOutfit(catalog,library);
    auto donors=new DonorLibrary(findWrathData());
    scope(exit) donors.close();
    SourceItem find(uint id)
    {
        foreach(item;catalog.items) if(item.id==id) return item;
        assert(false);
    }

    auto coat=find(22593), boots=find(28120);
    assert(!wardrobe.equipSet("Heavy 005",coat,0,0,donors).length);
    assert(wardrobe.worn[].count!(item=>item.id!=0)==6);
    auto chest=armorSlot("chest"), feet=armorSlot("boots");
    assert(wardrobe.worn[chest].id==coat.id);
    assert(wardrobe.scene.outfit[headSlot].attachments.length==1);
    assert(wardrobe.scene.outfit[shoulderSlot].attachments.length==2);
    auto atlas=wardrobe.scene.character.texture;
    assert(atlas.columns==1024 && atlas.rows==1024);
    auto upper=wardrobe.scene.outfit[chest].tiles[3];
    assert(upper.columns==512 && upper.rows==256);
    // Baking a larger projection must recover subtexel color variation.
    size_t detailed;
    for(uint y=0;y<upper.rows;y+=4) for(uint x=0;x<upper.columns;x+=4)
    {
        auto a=upper.sample((x+0.5)/upper.columns,(y+0.5)/upper.rows);
        auto b=upper.sample((x+2.5)/upper.columns,(y+2.5)/upper.rows);
        if(a[3] && b[3] && a!=b) ++detailed;
    }
    assert(detailed>100);
    auto first=wardrobe.scene;
    auto old=wardrobe.worn;
    wardrobe.equipPiece(boots,0,0,donors);
    assert(wardrobe.worn[feet].id==boots.id && old[feet].id!=boots.id);
    foreach(i,item;old) if(i!=feet)
    {
        assert(item.id==wardrobe.worn[i].id);
        assert(first.outfit[i] is wardrobe.scene.outfit[i]);
    }
    auto mixed=wardrobe.worn;
    auto scene=wardrobe.scene;
    assertThrown!Exception(wardrobe.equipPiece(find(28188),0,0,donors));
    assert(wardrobe.scene is scene && wardrobe.worn==mixed);
    wardrobe.changeCharacter(1,1,donors);
    assert(wardrobe.scene.sex==1 && wardrobe.scene.race==1 && wardrobe.worn==mixed);
    wardrobe.scene.selectMotion(2);
    wardrobe.scene.pose(300,true);
    assert(!wardrobe.scene.missing.length);

    // Wrath shrinks gnome pads and enlarges tauren pads on the socket bone.
    // Once posed, a fitted edge must have the length it had on the body.
    import equipmentart, scene;
    import std.math : sqrt;
    float distance(Vec3 a,Vec3 b)
    {
        return sqrt((a[0]-b[0])^^2+(a[1]-b[1])^^2+(a[2]-b[2])^^2);
    }
    auto otherSet=catalog.search("",true,"Armor","Arcane 002");
    SourceItem otherShoulders;
    foreach(i;otherSet)
    {
        auto item=catalog.items[i];
        if(targetFor(catalog.appearances[item.display].models[0].path,item.type).slot==3)
        { otherShoulders=item; break; }
    }
    assert(otherShoulders.id);
    foreach(r;[6,5])
    {
        auto item=otherShoulders;
        auto models=catalog.appearances[item.display].models;
        auto model=models[preferredVariant(models,races[r],false)];
        auto art=prepare(catalog,item,model,false);
        BodyTarget fitter;
        fitter.initialize(library,r,0,targetFor(model.path,item.type),DonorMatch.init);
        auto mesh=fitter.shoulderAt(catalog,model,art.geo,6);
        auto from=fitter.source(catalog,model);
        auto row=attachmentRecord(fitter.scene.model,6);
        auto socket=readPoint(row,8);
        auto pose=fitter.scene.motion.pose[number!ushort(row,4)];
        size_t localEdge;
        for(size_t t=0;t<art.geo.indices.length;t+=3)
        {
            auto tri=art.geo.indices[t..t+3];
            float center=0;
            foreach(id;tri) center+=art.geo.vertices[id].position[0];
            if((center>0)!=(socket[1]>0)) continue;
            Vec3[2] expected,actual;
            foreach(j;0..2)
            {
                expected[j]=fitArmor(art.geo.vertices[tri[j]].position,from,fitter.profile,1,0,[0,0,0],3);
                Vec3 p=mesh.vertices[mesh.indices[localEdge+j]].position;
                p[]+=socket[];
                actual[j]=pose.point(p);
            }
            assert(abs(distance(expected[0],expected[1])-distance(actual[0],actual[1]))<1e-4);
            localEdge+=3;
        }
        assert(localEdge==mesh.indices.length && localEdge>0);
    }

    foreach(sex;0..2)
    {
        wardrobe.equipSet("Heavy 005",coat,5,sex,donors);
        auto fitted=wardrobe.scene;
        foreach(clip;0..3)
        {
            fitted.selectMotion(clip);
            foreach(frame;0..19)
            {
                fitted.pose(frame*fitted.motion.duration/19,true);
                assert(fitted.crossingCount==0);
            }
        }
        foreach(slot;[headSlot,shoulderSlot]) foreach(a;fitted.outfit[slot].attachments)
            assert(a.mesh.indices.length>=150 && a.mesh.indices.length<=ushort.max);
    }

}

void main(string[] args)
{
    Affine transform;
    transform.m=[[0f,-2,0,1],[3f,0,0,-1],[0,0,0.5f,2]];
    Vec3 point=[1,2,-3];
    assert(transform.inverse().point(transform.point(point))==point);
    testLimbFits();
    testMeasuredArmorFit();
    testSkinning();
    testCrossings();
    if (args.length >= 2) testClientLibrary(args[1]);
    if (args.length >= 3) testStagedOutfit(args[1], args[2]);
    if (args.length == 4) testBrowserOutfit(args[1],args[3]);
}
