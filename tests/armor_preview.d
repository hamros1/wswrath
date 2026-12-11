module armor_preview;

import animation, armorscene, binaryio, contact, mesh;
import std.math : abs, isFinite;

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
    assert(male.character.texture.sample(0.6, 0.1) != male.character.texture.sample(0.2, 0.1));
    male.pose(0, true);
    male.pose(300, true);
    assert(male.character.positions is male.cloak.positions);
    auto female = new ArmorScene(library, 1, 1, 1, outfit);
    assert(female.missing.length == 1 && female.cloak.textured);
    assert(female.character.texture.sample(0.6, 0.1) == female.character.texture.sample(0.2, 0.1));
}

void main(string[] args)
{
    testSkinning();
    testCrossings();
    if (args.length >= 2) testClientLibrary(args[1]);
    if (args.length == 3) testStagedOutfit(args[1], args[2]);
}
