module app;

import componentblp, diffuse;
import equipment, donors, donorarchive;
import armor, attachments, baking, binaryio, display, fitting, mesh, mpq, vault, wrath;
import std.algorithm : canFind, all;
import std.ascii : isAlphaNum;
import std.conv : to;
import std.exception : enforce;
import std.file : mkdir, mkdirRecurse, rmdirRecurse, read, exists, getSize, remove;
import std.path : buildPath, dirName;
import std.stdio : writeln, writefln, stderr, File;
import std.string : split, toLower;
import std.getopt : getopt, config;

enum help = q"HELP
wswrath — WildStar to Wrath equipment tools

  list INDEX [substring]                   list archive paths (case-insensitive)
  extract INDEX ARCHIVE MEMBER NEW_FILE     extract one SHA-1-checked member
  inspect MODEL.m3 | IMAGE.tex             inspect mesh sections or texture format
  inspect INDEX ARCHIVE MEMBER              inspect an archived M3 or TEX in memory
  texture IMAGE.tex NEW_FILE.blp            convert a supported v3 texture
  icon ICON.tex STAGING_DIR ICON_NAME         write Interface/Icons/ICON_NAME.blp
  display BASE.dbc DONOR_ID NEW_ID NAME NEW_FILE.dbc [ICON_NAME]
                                           clone a weapon appearance for NAME
  pack STAGING_DIR NEW_FILE.MPQ             package the staged client files
  weapon MODEL.m3 IMAGE.tex NEW_DIR NAME [mesh-index] [scale]
           [--donor=WEAPON.m2|auto] [--type=Dagger] [--wow-data=DIR] [--sockets-only] [--flip-tip] [--flip-face] [--anchors=S0,S1,S2,D0,D1,D2]
                                           write M2, SKIN and BLP; donor supplies enchant sockets
  shoulder MODEL.m3 IMAGE.tex DONOR.m2 STAGING_DIR NAME [--mesh=N] [--mirror-y]
           [--anchors=S0,S1,S2,D0,D1,D2]   fit one shoulder and export M2, SKIN and BLP
  --normal=NORMAL.tex bakes fixed-light surface detail for rigid exports and armor-bake.
  --glow=GLOW.tex adds a looping emissive layer to rigid equipment exports.
  points MODEL.m3 [mesh-index] | DONOR.m2   list landmark indices and XYZ in Wrath space
  shoulder-display BASE.dbc DONOR_ID NEW_ID LEFT_NAME RIGHT_NAME NEW_FILE.dbc [ICON_NAME]
  head | shield | offhand MODEL.m3 IMAGE.tex DONOR.m2 STAGING_DIR NAME [fit options]
                                           head also requires --variant=HuM (race and sex)
  armor-sections CHARACTER00.skin          list section indices and geoset IDs for baking
  armor-bake REGION MODEL.m3 IMAGE.tex CHARACTER.m2 CHARACTER00.skin STAGE NAME
             --sections=N[,N] [--anchors=S0,S1,S2,D0,D1,D2 | --fit-regions=TU,TL]
             [--mesh=N] [--sex=U] [--reach=0.1] [--prefit]
  armor-texture REGION IMAGE.tex STAGE NAME [U|M|F]   stage prepared component art
  armor-display SLOT BASE.dbc DONOR_ID NEW_ID NAME NEW_FILE.dbc [REGION ...] [--icon=NAME]
  Body regions: AU AL HA TU TL LU LL FO. Use cape for a cloak texture.
HELP";

size_t[] indexList(string list)
{
    size_t[] result;
    enforce(list is null || list.length, "Empty index list");
    if (list.length)
        foreach (entry; list.split(",")) result ~= entry.to!size_t;
    return result;
}

private Bytes equipmentColor(string path, string normal)
{
    import materials : bakeNormalDetail;
    import diffuse : Diffuse;
    auto tex = load(path);
    return normal.length ? bakeNormalDetail(Diffuse(tex),Diffuse(load(normal))) : tex;
}

void run(string[] args)
{
    if (args.length < 2 || args[1] == "--help") { writeln(help); return; }
    switch (args[1])
    {
    case "list":
        enforce(args.length == 3 || args.length == 4, help);
        auto term = args.length == 4 ? args[3].toLower : "";
        new Catalog(args[2]).walk((e) {
            if (e.path.toLower.canFind(term)) writeln(e.path);
        });
        break;
    case "extract":
        enforce(args.length == 6, help);
        saveNew(args[5], extract(args[3], new Catalog(args[2]).find(args[4])));
        break;
    case "inspect":
        enforce(args.length == 3 || args.length == 5, help);
        auto bytes = args.length == 3 ? load(args[2]) :
            extract(args[3], new Catalog(args[2]).find(args[4]));
        if (bytes.length >= 4 && number!uint(bytes,0) == 0x474658)
        {
            enforce(bytes.length >= 112, "Truncated TEX header");
            writefln("TEX v%s  %sx%s  mips %s  format %s  JPEG-family %s",
                     number!uint(bytes,4), number!uint(bytes,8), number!uint(bytes,12),
                     number!uint(bytes,24), number!uint(bytes,28), number!uint(bytes,32) != 0);
        }
        else describeMesh(bytes);
        break;
    case "texture":
        enforce(args.length == 4, help);
        saveNew(args[3], textureToBLP(load(args[2])));
        break;
    case "icon":
        enforce(args.length == 5, help);
        checkName(args[4]);
        auto input = load(args[2]);
        enforce(number!uint(input, 8) == number!uint(input, 12), "Use a square inventory icon");
        auto icon = textureToBLP(input);
        auto dir = buildPath(args[3], "Interface", "Icons");
        mkdirRecurse(dir);
        saveNew(buildPath(dir, args[4] ~ ".blp"), icon);
        break;
    case "display":
        enforce(args.length == 7 || args.length == 8, help);
        checkName(args[5]);
        auto iconName = args.length == 8 ? args[7] : "";
        if (args.length == 8) checkName(iconName);
        saveNew(args[6], addDisplay(load(args[2]), args[3].to!uint, args[4].to!uint, args[5], iconName));
        break;
    case "pack":
        enforce(args.length == 4, help);
        saveNew(args[3], packDirectory(args[2]));
        break;
    case "points":
        enforce(args.length == 3 || args.length == 4, help);
        auto data = load(args[2]);
        Vec3[] points;
        if (span(data, 0, 4) == cast(Bytes)"MD20")
        {
            enforce(args.length == 3, "Reference indices use the full M2 vertex array");
            points = referencePositions(data);
        }
        else points = meshPositions(readMesh(data, args.length == 4 ? args[3].to!size_t : 0, 1));
        foreach (i, p; points) writefln("%s %s %s %s", i, p[0], p[1], p[2]);
        break;
    case "armor-sections":
        enforce(args.length == 3, help);
        listSections(load(args[2]));
        break;
    case "armor-display":
        string iconName;
        getopt(args, config.caseSensitive, "icon", &iconName);
        enforce(args.length >= 8, help);
        checkName(args[6]);
        if (iconName !is null) checkName(iconName);
        saveNew(args[7], armorDisplay(load(args[3]), args[2], args[4].to!uint, args[5].to!uint,
                                      args[6], args[8 .. $], iconName));
        break;
    case "armor-texture":
        enforce(args.length == 6 || args.length == 7, help);
        checkName(args[5]);
        auto target = textureFile(args[4], args[5], regionIndex(args[2]), args.length == 7 ? args[6] : "U");
        auto region = regions[regionIndex(args[2])].scaled(clientTexelScale);
        auto tex = load(args[3]);
        auto data = region.key == "cape" ? textureToBLP(tex) : preparedComponent(Diffuse(tex),region.w,region.h);
        mkdirRecurse(dirName(target));
        saveNew(target, data);
        break;
    case "armor-bake":
        size_t selection = 0;
        string anchors, sections, meshes, fitRegions, normal, sex = "U";
        bool fitted, opaque;
        double reach = 0.1;
        getopt(args, config.caseSensitive, "mesh", &selection, "sections", &sections, "meshes", &meshes,
               "anchors", &anchors, "fit-regions", &fitRegions, "sex", &sex, "reach", &reach, "prefit", &fitted, "normal", &normal, "opaque", &opaque);
        enforce(args.length == 9, help);
        checkName(args[8]);
        auto index = regionIndex(args[2]);
        enforce(!fitted || (anchors is null && fitRegions is null), "--prefit already has character-space coordinates");
        enforce(anchors is null || fitRegions is null, "Choose either landmark or bounds fitting");
        Region[] bounds;
        foreach (key; (fitRegions is null ? [args[2]] : fitRegions.split(",")))
            bounds ~= regions[regionIndex(key)];
        auto target = textureFile(args[7], args[8], index, sex);
        auto geo = readBakeMeshes(load(args[3]), meshes.length ? indexList(meshes) : [selection]);
        auto baked = bakeRegion(geo, equipmentColor(args[4],normal), load(args[5]), load(args[6]), regions[index],
                                indexList(anchors), indexList(sections), bounds, reach, fitted, opaque, false, regions[index].key == "cape" ? 1 : clientTexelScale);
        mkdirRecurse(dirName(target));
        saveNew(target, regions[index].key == "cape" ? baked : componentBLP(baked));
        break;
    case "head":
    case "shield":
    case "offhand":
    case "shoulder":
        size_t selection = 0;
        bool mirror;
        string anchors, variant, glow, normal;
        getopt(args, config.caseSensitive, "mesh", &selection, "mirror-y", &mirror, "anchors", &anchors,
               "variant", &variant, "glow", &glow, "normal", &normal);
        enforce(args.length == 7, help);
        auto name = args[6];
        checkName(name);
        string component;
        switch (args[1])
        {
        case "head":
            enforce(variant.length == 3 && (variant[2] == 'M' || variant[2] == 'F') &&
                    ["Hu","Or","Dw","Ni","Sc","Ta","Gn","Tr","Be","Dr","Go"].canFind(variant[0..2]),
                    "Choose a stock helmet suffix, e.g. --variant=HuM");
            name ~= "_" ~ variant;
            component = "Head";
            break;
        case "shield": component = "Shield"; break;
        case "offhand": component = "Weapon"; break;
        default: component = "Shoulder"; break;
        }
        enforce(args[1] == "head" || variant is null, "--variant is for helmets");
        auto geo = readMesh(load(args[2]), selection, 1);
        auto scale = fitRigid(geo, referencePositions(load(args[4])), indexList(anchors), mirror);
        saveEquipment(args[5], component, name, geo, textureToBLP(equipmentColor(args[3],normal)), WeaponSockets.init, glow.length ? load(glow) : null);
        writefln("%s fit, uniform scale %g", anchors.length ? "Landmark" : "Bounds", scale);
        break;
    case "shoulder-display":
        enforce(args.length == 8 || args.length == 9, help);
        checkName(args[5]);
        checkName(args[6]);
        auto iconName = args.length == 9 ? args[8] : "";
        if (args.length == 9) checkName(iconName);
        saveNew(args[7], addDisplay(load(args[2]), args[3].to!uint, args[4].to!uint,
                                   args[5], iconName, args[6]));
        break;
    case "weapon":
        string donorPath, anchors, glow, normal, kind, data, meshes;
        bool orient,flipTip,flipFace,socketsOnly;
        getopt(args, config.caseSensitive, "donor", &donorPath, "meshes",&meshes,"sockets-only",&socketsOnly,"orient-to-donor",&orient,"flip-tip",&flipTip,"flip-face",&flipFace,"type", &kind, "wow-data", &data, "anchors", &anchors, "glow", &glow, "normal", &normal);
        enforce(anchors is null || donorPath.length, "Weapon landmarks require --donor=WEAPON.m2");
        enforce(args.length >= 6 && args.length <= 8, help);
        auto name = args[5];
        checkName(name);
        auto selection = args.length >= 7 ? args[6].to!size_t : 0;
        auto scale = args.length == 8 ? args[7].to!float : 1f;
        auto geo = meshes.length ? readBakeMeshes(load(args[2]),indexList(meshes),scale) : readMesh(load(args[2]), selection, scale);
        auto tex = textureToBLP(equipmentColor(args[3],normal));
        WeaponSockets sockets;
        enforce(!(orient || flipTip || flipFace) || donorPath.length,"Orientation requires a donor");
        enforce(!socketsOnly || !(orient || flipTip || flipFace),"Choose donor orientation or --sockets-only");
        orient=!socketsOnly;
        if (donorPath == "auto")
        {
            auto library = new DonorLibrary(data.length ? data : findWrathData());
            scope(exit) library.close();
            auto target = weaponTarget(args[2],kind);
            auto chosen = library.choose(target,meshPositions(geo));
            enforce(chosen.path.length,"No compatible weapon donor. Specify --type or an M2 path.");
            donorPath = chosen.path;
            writeln(chosen.label(target));
        }
        if (donorPath !is null)
        {
            auto model=load(donorPath);
            if(orient)
            {
                applyFit(geo,weaponAlignment(meshPositions(geo),referencePositions(model),indexList(anchors),flipTip,flipFace));
                sockets=readWeaponSockets(model);
            }
            else sockets = fitWeaponSockets(model, geo, indexList(anchors));
        }
        auto root = args[4];
        enforce(!exists(root), "Output directory already exists");
        mkdir(root);
        scope(failure) rmdirRecurse(root);
        saveEquipment(root, "Weapon", name, geo, tex, sockets, glow.length ? load(glow) : null);
        if (sockets.records.length) writefln("Transferred %s donor attachment points", sockets.records.length);
        break;
    default: throw new Exception(help);
    }
}

int main(string[] args)
{
    try { run(args); return 0; }
    catch (Exception e) { stderr.writeln("wswrath: ", e.msg); return 1; }
}
