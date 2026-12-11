# WildStar to Wrath

A D command-line toolkit for fitting WildStar equipment and baking armor textures for WoW 3.3.5a (build 12340). The executable reads WildStar PACK indexes and archives, exports M2, SKIN and BLP2 files, adds an equipment display to a copy of the active client DBC, and packages a staging directory as MPQ v0.

## Screenshots

**Equip a set.** Heavy 005 on a male Tauren in the WildStar item browser. Click another piece to swap that slot, or change race to check the fit.

![WildStar item browser showing the six-piece Heavy 005 outfit on a Tauren](docs/screenshots/heavy-005-tauren.png)

**Fit a weapon.** The Fleetblade and its Wrath donor appear side by side. Pick the hilt, tip and guard on each to align the models and inspect the donor’s enchant attachment points.

![Weapon fitting view showing the Fleetblade and its Wrath donor with attachment markers](docs/screenshots/fleetblade-fitting.png)

**Inspect an export.** The armor viewer shows the staged outfit on a human character. Use the motion controls and intersection highlighting to inspect the fit.

![Armor preview with an exported outfit equipped and the animation timeline below the character](docs/screenshots/exported-armor.png)

## Build and inspect

Build on 64-bit Linux with DMD, DUB and zlib development files. Install xz-utils to read LZMA archive members. Building the project uses the D standard library and system zlib.

```sh
dub build --build=release
bin/wswrath --help
bin/wswrath list /path/to/ClientData.index weapon
bin/wswrath inspect /path/to/ClientData.index /path/to/ClientData.archive 'Art/path/from/list.m3'
```

For a TEX member, the same inspector prints its size, mip count, format and JPEG-family flag. For an M3, it prints zero-based mesh numbers, vertex and index counts, material selector numbers and the model's referenced texture paths. Choose the visible mesh and its diffuse texture. A slash or backslash is accepted in archive member paths. Archive reading uses a read-only mapping and decompresses one selected member. The member's digest must match the archive key.

## Browse WildStar items

Click **WildStar items…** in either viewer window, or run the browser directly. It looks for the archives in `~/Downloads/Patch`. Use **Choose Patch folder…**, set `WSWRATH_PATCH`, or supply a directory on launch for another installation.

```sh
dub build --config=viewer --build=release
bin/wswrath-viewer --items /path/to/WildStar/Patch
```

The browser opens by default. Search by name, item ID, type, or appearance. To open a specific item, run `bin/wswrath-viewer --items --search=22593`. **Category** filters equipment by family. The **Archive /** categories list M3 files by asset folder, including characters, creatures, props and effects. Some archive models use geometry or materials outside the previewer's supported formats.

For endgame looks, choose **Raid artwork** or **Level 50 gear** beside the search box. Raid artwork uses the source model’s raid naming. Level 50 gear uses the required character level in the WildStar item record. Both views show modeled gear with a recognized Wrath slot, ranked by WildStar quality and then power. Choose **Weapons** and search a WoW type such as `dagger`, or choose **Armor** and open the **Armor set** menu. For example, try **Fiendish Freebooter’s Flayers** (item `90233`) for a rogue, or **Raid warrior 006** for armor.

**Unique looks** groups item records that share model, material and color bindings. The count on a row shows how many matching items use that look. Turn it off to list every matching item ID. Searches run before grouping, so an exact item ID still works. **Armor set** lists groups containing modeled armor in the current search and category. The number beside a set counts distinct looks. **Show matching set** opens the selected piece’s group and clears the search. The catalog reads starting outfits, named sets and visual colorways from the local data.

Choose an **Armor set** and click **Equip set** to wear it on the WoW character directly in the browser. You can also select a single armor piece and click **Equip set** to load its matching set. When several pieces share a slot, the selected piece takes priority. Browse to another set or search for an item, then single-click a piece to replace that slot. Changing the filters or page keeps the current outfit equipped. Hover over the equipped-piece list for the full names. Switch race or model to refit the outfit, choose a motion and click **Play** to inspect it, or use **Back to item** for individual fitting.

**Fit to WoW** starts enabled. The browser selects a stock Wrath donor using the destination slot, weapon subclass or armor material. For rigid equipment it compares model proportions. Weapons require mapped enchant attachments, shoulders require both sides, and helmets require a model for the chosen race and sex. Claws default to daggers for the rogue workflow. Change the type to **Fist weapon** for a fist port. Use **Open M2…** or pick hilt, tip and guard to refine a weapon. **Copy donor** gives the stock item ID, display ID and any extracted model paths. The viewer reads stock MPQs with StormLib (libstorm9 on Debian). **Wrath Data…** selects the client directory when auto-detection needs a path.

Choose a race and sex to load a corresponding source armor variant when available. Boot and trouser fits use separate cross-sections for each leg. Gloves and sleeves use the character’s arm span and posture. For baked armor, **Focus item** frames the piece on the character and **Show fitted mesh** overlays the source silhouette. Size and lift adjust the fit. **Copy fitted bake inputs** preserves these adjustments. The browser samples the original material into a 1024 × 1024 body atlas when previewing projected garments. Staged previews use the exported Wrath component textures. The Heavy 005 tauren helmet and pauldrons have race-specific fits checked against the animated muzzle, hump and arms. Melee swings can still bring the forearm across the armor. The staged **Armor preview** window plays character animations. Prepare the character library with `--prepare-characters` as described below.

The dye channel selector uses armor dye masks and the game's color ramp. **Normals** toggles surface lighting. Supported SkinFX mask and gradient pairs get an approximate pulsing emission on their assigned mesh. Source skin layers, arbitrary shaders and particle systems have different rendering requirements.

**Copy source paths** copies the selected material's M3, color TEX and available normal or glow arguments for the CLI. With **All meshes** selected it uses the largest section for a single-mesh export. **Copy fitted bake inputs** copies the fitted geometry, dyed color, target character and options for `armor-bake`. Place these after the region name and add the output directory and texture name. In the combined garment view the bake uses the sections sharing its armor atlas.

Wrath can display the baked dye color and fixed lighting detail from `--normal=MAP.tex`. A rigid equipment export can use `--glow=GLOW.tex` to write a second M2 material with looping opacity. Painted body slots use static textures. Each additional in-game dye colorway needs its own appearance.

## Batch port a set and weapons

Click **Copy port command** in the WildStar browser header to export a selected piece, the selected armor set, or the outfit currently on the character. In outfit view the command lists the exact equipped pieces, including swaps from other sets. Paste it into a terminal from a directory where you want the output. A selected set exports its distinct armor looks. You can add weapons by their WildStar item IDs to package everything together. The same command works headlessly.

```sh
bin/wswrath-viewer port --set='Heavy 005' --item=28188 --variant=HuM \
  --all-variants --out=heavy-fleetblade
```

Open the exported outfit with `bin/wswrath-viewer --armor --port=heavy-fleetblade`. The preview equips the first exported appearance for each armor slot. Choose a race, select a motion and enable **Highlight intersections** to inspect contact on the moving model.

The example stages the Heavy 005 armor and the Fleetblade. An item-only job can use `--type=Dagger` or another weapon type. A copied single-weapon command preserves the fitted mesh section and any completed landmark fit. Batch armor uses the original item dye preset and automatic fit. For a manually adjusted armor piece use **Copy fitted bake inputs**.

The default job targets the selected race and sex. Add `--all-variants` for all 20 playable Wrath helmet suffixes and both sexes’ body textures. Wrath shares a body texture across races of the same sex, so `--variant` determines which race supplies the projection for those textures. Projected boots and gloves follow the WoW geoset silhouette. Helmets and weapons combine sections sharing their primary material. Shoulders and helmets fit to the target body before conversion to attachment-local coordinates. The manifest lists the selected sections so multi-material pieces can be reviewed. Each piece uses its source icon when the archive has a matching standalone square texture. Other pieces inherit the donor icon.

The new output directory contains the following files.

- `manifest.json` records source items and models, WoW item and display IDs, donors, variants, regions and mesh sections.
- `stage/` contains the models, skins, textures and both DBCs. Use the staged armor preview to inspect the exported results on a moving character.
- `wswrath-port.MPQ` packages the staging tree. The base DBCs come from the selected client, including root custom patch archives. Supply `--base-dbc=DIR` to build on a specific pair of active DBCs.
- `realm.sql` is a dMaNGOS world-database script for review. It clones the stock donor’s gameplay stats and requirements into each new item. Choose free ID ranges with `--first-item` and `--first-display`. Apply the reviewed DBCs and SQL together when deploying, and ensure the new client assets and DBCs have priority over earlier custom patches. Export only writes the output and local donor cache.

### See full armor detail in WoW

Batch exports and `armor-bake` sample the original garment material at the highest resolution used by the build-12340 body compositor. For example, an upper torso tile is 256 × 128. Each tile has its own palette, transparency and smaller mip levels. The client can select a smaller mip when its character detail is set lower.

To use the 512 × 512 body atlas, close WoW, set these values in the client’s `WTF/Config.wtf`, and relaunch. This requires a client running with at least two processors available.

```text
SET componentTextureLevel "9"
SET componentThread "1"
SET componentCompress "1"
```

The item browser previews the source on a 1024 × 1024 atlas. Open the exported job in **Armor preview** to inspect the actual palette and tile resolution. The game also applies its own compression, filtering and lighting. Helmets, shoulders and weapons use separate model textures.

## Weapon fitting viewer

The Linux desktop viewer uses GTK 3 and Cairo. Build it alongside the CLI. The default DUB configuration builds `bin/wswrath` and the viewer configuration builds `bin/wswrath-viewer`. Both use the same D landmark transform and donor attachment lookup.

```sh
dub build --build=release
dub build --config=viewer --build=release
bin/wswrath-viewer
```

Open the custom weapon in the left pane and the donor in the right pane. Use extracted files. The left pane accepts a WildStar M3 or an exported Wrath M2. Each M2 requires its matching `00.skin` alongside it. The donor also needs mapped enchant attachment points. The mesh selector uses the same zero-based M3 section indices as the CLI. Choose **Texture…** to preview a diffuse TEX or BGRA/BC1/BC2/BC3 BLP2. For a staged M2, the viewer automatically reads its same-name BLP when present. Geometry without a texture uses shaded color.

1. Click the hilt on each weapon, then the tip, then a point on the same side of each guard. The white ring highlights the nearest corner of the visible triangle under the pointer. Right-drag to orbit, middle-drag to pan, and scroll to zoom. Both panes share the camera while a fit is active.
2. Watch the numbered gold markers. The right pane shows the donor's original enchant slots. The left rotates the whole selected weapon into the donor’s frame and displays the enchant points there. **Flip tip** reverses the weapon and **Flip face** rolls it 180 degrees. A completed landmark fit overrides those automatic axes. Enable **Donor overlay** to compare the two silhouettes in the same frame. Select any landmark button to change that pair. An invalid fit gives a message so you can correct it.
3. Click **Copy CLI fit** and paste the arguments after the model name in `wswrath weapon MODEL.m3 IMAGE.tex NEW_DIR NAME`. For an M3, the copied arguments include the selected section and scale. For a staged M2, use the original M3 section and scale from that export, then append the copied donor and anchor options.

You can also open a pair directly, specify a texture, or restore a set of picks with `--anchors=S0,S1,S2,D0,D1,D2`.

```sh
bin/wswrath-viewer weapon.m3 Sword_2H_Claymore_A_01.m2 --mesh=0 --scale=1 --texture=diffuse.tex
```

The viewer shows bind-pose geometry and socket placement. Use the Wrath client to check animated enchant particles and the equipped weapon in motion.

## Preview armor in motion

Open **Armor preview…** in the weapon viewer or launch it directly with `bin/wswrath-viewer --armor`. The armor window reads the actual Wrath character mesh, skin weights, attachment sockets and animation tracks. It supports the male and female models of all ten playable races.

On a new installation, prepare a character library once from your build-12340 client. The extraction command requires `smpq` on your path or the `SMPQ` environment variable pointing to its executable. It reads the client archives and writes the library to `~/.cache/wswrath/characters-12340` by default. A pre-extracted folder containing the same `Character/<Race>/<Sex>/` tree also works with **Character library…** or `--characters=ROOT`.

```sh
bin/wswrath-viewer --prepare-characters /path/to/WoW/Data
bin/wswrath-viewer --armor --stage=stage --slot=Shoulders --display=990002
```

1. Choose **Staging folder…** and select the export root containing `DBFilesClient/ItemDisplayInfo.dbc` and the `Item` tree. Pick the equipment slot, enter the item's **display ID**, and click **Equip**. Repeat to layer an outfit. The outfit stays equipped when you switch race or model.
2. Select idle, walk, run, one-handed attack or two-handed attack and click **Play**. Drag the timeline to pause on a pose. Drag the character to orbit, middle-drag to pan and scroll to zoom.
3. Enable **Highlight intersections** to outline armor triangles crossing the visible character surface in red. The count updates with the pose. Inspect nearby frames and other angles, especially at the shoulder and wrist. Fully enclosed pieces, contact between armor pieces, and hair or facial customization need a separate visual check.

Helmets use the staged variant for the selected race and sex. Shoulders, shields and held off-hands follow their character sockets. Painted clothing is composited onto a neutral body texture using the staged male, female or universal regions. Robes and capes use the character's animated garment sections. The intersection check covers rigid pieces and capes. Painted layers share the character surface. The preview uses the character's skeletal animation and has no separate cloth simulation.

## Export and package a weapon

The paths and numeric IDs below are examples. Substitute the two archive paths you found above, an existing weapon donor display in your active DBC, and an unused display ID. For a layered client, export the effective build-12340 `DBFilesClient/ItemDisplayInfo.dbc` from its MPQs, including any previously installed custom appearances.

```sh
index=/path/to/ClientData.index
archive=/path/to/ClientData.archive
bin/wswrath extract "$index" "$archive" 'Art/path/from/list.m3' weapon.m3
bin/wswrath extract "$index" "$archive" 'Art/path/from/inspect.tex' diffuse.tex
bin/wswrath weapon weapon.m3 diffuse.tex stage TestBlade 0 1.0
mkdir -p stage/DBFilesClient
bin/wswrath display /path/to/ItemDisplayInfo.dbc 563 990001 TestBlade stage/DBFilesClient/ItemDisplayInfo.dbc
bin/wswrath pack stage patch-W.MPQ
```

The last two `weapon` arguments select the mesh and uniform scale. The model name must match in both commands. The generated DBC record inherits the donor's inventory icon and visual IDs. The weapon M2 supplies the attachment points used to position enchant effects. The model embeds the path to its own BLP. The `display` command rejects duplicate IDs, including collisions with existing custom appearances.

Place the finished MPQ in a test client's `Data` directory under an available patch name that loads after the DBC it extends. Point a test weapon's server-side `item_template.displayid` at the new display ID. The server-item executable from the preceding project handles custom item entries. The MPQ supplies the artwork. Check the drawn and sheathed model, grip, scale, bag icon, and a weapon-dependent ability in game.

`weapon` creates a fresh staging directory. To package several weapons, export each into its own directory, combine the `Item` trees under a common staging root, and feed the previous DBC output into each subsequent `display` invocation. Include only the final DBC in the archive. File-producing commands require fresh output filenames.

## Weapon enchant glows

Pass an extracted build-12340 weapon M2 to the `weapon` command when exporting an enchantable weapon. For example, the stock display 563 claymore uses `Item/ObjectComponents/Weapon/Sword_2H_Claymore_A_01.m2` and has five enchant points. Choose a donor with a similar grip and blade shape.

```sh
bin/wswrath weapon weapon.m3 diffuse.tex stage TestBlade 0 1.0 --donor=Sword_2H_Claymore_A_01.m2
```

With a donor, the exporter aligns the custom mesh’s long axis and blade face to the donor, scales it to donor length and transfers the original bind-space enchant positions, IDs and lookup slots. Use `--flip-tip` or `--flip-face` to change the automatic orientation, or provide three landmarks per weapon. For a model already fitted by hand, `--sockets-only` keeps its geometry and maps the donor sockets onto it. An export without a donor uses the original converted mesh.

For different orientations or grip proportions, run `points weapon.m3 0` and `points Sword_2H_Claymore_A_01.m2`. Add `--anchors=S0,S1,S2,D0,D1,D2` to the export, replacing each placeholder with a vertex index. Choose a point at the hilt, a point at the tip, and a third off that line on the same side of each guard. Give the three custom indices first, followed by their donor counterparts. The hilt and tip control placement, direction and length. The guard point controls roll.

Sockets use the donor's bind pose and follow the custom weapon's rigid root. Animated movement of individual donor sockets is outside this export. The enchant itself must have a visual and be applied to the equipped item. Rebuild the MPQ with the new M2 and check the glow with the weapon drawn in the client.

## Fit a pair of shoulders

Use a stock left and right shoulder M2 as fitting references. For example, donor display 1057 in the tested client uses `LShoulder_Leather_A_01.m2` and `RShoulder_Leather_A_01.m2` under `Item/ObjectComponents/Shoulder`. Extract those files from your client. Each side is fitted in its own donor’s attachment-local coordinates. Supply a source mesh section that contains just one pauldron.

For a first pass, the tool retains the source’s Wrath-space orientation, matches the longest bounding-box dimension with a uniform scale, and aligns the box centers. This works best when the two meshes already face the same way. The following example stages a pair from one source, reflecting the second across the Wrath Y axis. Use the actual right-side source without `--mirror-y` for asymmetric artwork. Substitute an unused display ID and output MPQ name.

```sh
bin/wswrath shoulder pauldron.m3 diffuse.tex LShoulder_Leather_A_01.m2 stage LTestGuard --mesh=0
bin/wswrath shoulder pauldron.m3 diffuse.tex RShoulder_Leather_A_01.m2 stage RTestGuard --mesh=0 --mirror-y
mkdir -p stage/DBFilesClient
bin/wswrath shoulder-display /path/to/ItemDisplayInfo.dbc 1057 990002 LTestGuard RTestGuard stage/DBFilesClient/ItemDisplayInfo.dbc
bin/wswrath pack stage patch-S.MPQ
```

For a rotated or off-center pauldron, use three corresponding vertices on each mesh. The first pair sets the pivot, such as a point on the inner rim. The second sets direction and scale, such as the outer tip. The third sets roll, such as a point on the front edge away from the first two points’ line. The first two pairs match exactly up to rounding. The third determines a plane, so the mesh keeps its proportions even when the two landmark triangles have different shapes.

```sh
bin/wswrath points pauldron.m3 0
bin/wswrath points LShoulder_Leather_A_01.m2
# Example indices only. Use three source indices followed by their donor counterparts.
bin/wswrath shoulder pauldron.m3 diffuse.tex LShoulder_Leather_A_01.m2 trial LTestGuard --mesh=0 --anchors=2,18,9,3,14,7
```

`points` prints zero-based vertex indices and XYZ in Wrath space. Source indices are local to the selected M3 section. Donor indices cover the full M2 vertex array. Reflection preserves vertex numbering, flips normals across the same axis and reverses triangle winding. Export to a fresh name or trial directory when refining a fit. The optional final icon argument to `shoulder-display` works like `display`.

The fit uses the donor mesh as a placement reference. Character collision and animation are outside the solver. Check both shoulders on the intended race and sex combinations in idle and attack poses. Body armor uses the texture baker below.

## Fit other armor

Choose a donor display from the **same equipment slot** in the effective client DBC. Its geoset choices determine the available garment shape, such as a short cuff, boot, or long robe. Its helmet visibility settings and icon are also inherited. Cloth, leather, mail and plate use the same export commands. The server item supplies the slot and armor class.

| Slot for `armor-display` | Export | Typical painted regions |
| --- | --- | --- |
| `head` | Fit a rigid model per race and sex with `head` | Embedded diffuse |
| `shield`, `offhand` | Fit against a stock shield or held-in-offhand model | Embedded diffuse |
| `chest`, `shirt` | Bake onto torso and any sleeves | TU TL AU AL |
| `robe` | Choose a robe donor and include the skirt | TU TL LU LL and sleeves as needed |
| `tabard` | Ordinary fixed-art tabard donor | TU TL |
| `waist` / `belt` | Paint the belt band | LU or TL, as on the donor |
| `legs` | Pants or kilt donor | LU LL |
| `feet` / `boots` | Boots donor | LL FO |
| `wrist` / `bracers` | Wrist donor | AL |
| `hands` / `gloves` | Gloves donor | HA AL |
| `cloak` / `cape` | Bake the selected character cape section or supply cape-ready art | cape |
| `neck`, `finger` / `ring`, `trinket`, `relic` | Clone the donor and optionally set the inventory icon | No equipped mesh |

### Helmets, shields and held off-hands

The rigid fit options match `shoulder`. Export each helmet variant against the corresponding donor. All variants share the base display name. For example, these commands build one human male variant using a stock donor and bind it to a new display.

```sh
bin/wswrath head helm.m3 color.tex Helm_Leather_D_01_HuM.M2 stage TrialHelm --variant=HuM
mkdir -p stage/DBFilesClient
bin/wswrath armor-display head base.dbc 1123 990003 TrialHelm stage/DBFilesClient/ItemDisplayInfo.dbc
```

For all ten playable races, repeat the fit with each of `Hu Or Dw Ni Sc Ta Gn Tr Be Dr` and both `M` and `F`. For example, `--variant=TaF` writes `TrialHelm_TaF.m2` and its matching SKIN and BLP. The tool also accepts the stock goblin prefix `Go`. A package needs a variant for every race and sex intended to wear the helmet. Use three landmarks when a bounds fit puts a brim or visor at the wrong height.

```sh
bin/wswrath shield shield.m3 color.tex Shield_Rectangle_B_01.m2 stage TrialShield
bin/wswrath armor-display shield base.dbc 1644 990004 TrialShield shield.dbc
```

### Bake a body armor texture from an M3

Use a stock Wrath character M2 in its bind pose, its matching highest-detail SKIN, one source armor section and its diffuse TEX. Select the target SKIN **section indices** that the chosen donor displays. For a cloak use the appropriate cape geoset. `armor-sections` lists the indices alongside their geoset IDs. For a first fit, `--sections=0 --fit-regions=TU,TL` sizes and centers the garment against the portion of section zero covered by the two torso regions. Substitute the actual section indices. When omitted, the fit region defaults to the current output region. Use the same fit regions and sections for every piece of a multi-region bake so the source stays aligned across seams.

For a landmark fit, use `points` to identify three corresponding vertices on the garment and character. Pick an origin, a second point to establish scale and direction, and a third off that line. Reuse the same anchors for all regions of a single garment on that character.

```sh
bin/wswrath armor-sections HumanMale00.skin
bin/wswrath points chest.m3 0
bin/wswrath points HumanMale.M2

# Illustrative indices. Select landmarks and sections for your own models.
anchors=2,18,9,326,501,284
for region in TU TL; do
  bin/wswrath armor-bake "$region" chest.m3 diffuse.tex HumanMale.M2 HumanMale00.skin stage TrialChest \
    --mesh=0 --sections=0 --anchors="$anchors" --sex=M --reach=0.1
done
mkdir -p stage/DBFilesClient
bin/wswrath armor-display chest base.dbc 684 990005 TrialChest stage/DBFilesClient/ItemDisplayInfo.dbc TU TL
bin/wswrath pack stage patch-A.MPQ
```

The baker fits the source geometry to the selected region bounds or landmarks, rasterizes the selected character triangles in Wrath UV space, then samples the closest point on the source garment for each destination texel. `--reach` is the maximum transfer distance in Wrath model units. Smaller values can prevent color bleeding between nearby surfaces. Uncovered pixels are transparent. Raw BGRA, BC1/2/3 and JPEG-family TEX inputs use the same conversion path as the texture exporter. Body outputs use paletted BLP2 with 8-bit alpha and a complete mip chain sized for the 512 × 512 Wrath atlas. The character keeps its animated donor silhouette. Projecting a spike onto the body transfers its color and loses its protruding shape.

Body texture stems are shared across races. Use `--sex=U` for one universal texture or export matching `M` and `F` versions using suitable target models. With the example's `M` output, add a female bake or a universal fallback before using the patch for both. Pick a fresh output name or staging directory for a new trial. Cloth layers from several items still follow the client's equipment layering.

### Prepared component art, capes and icons

If artwork already fits the destination UV layout, stage its TEX directly. Use `AU AL HA TU TL LU LL FO` for upper arm, lower arm, hand, upper torso, lower torso, upper leg, lower leg and foot. Set the same regions on `armor-display`. It clears unselected body textures on the cloned row, preserving donor geosets and effects.

```sh
bin/wswrath armor-texture AL bracer.tex stage TrialBracer U
bin/wswrath armor-display bracers base.dbc 3597 990006 TrialBracer bracer.dbc AL
bin/wswrath armor-texture cape cloak.tex stage TrialCape
bin/wswrath armor-display cloak base.dbc 13963 990007 TrialCape cape.dbc
```

Capes use a single unsuffixed BLP under `Item/ObjectComponents/Cape`. Pass `--icon=INV_Name` to any `armor-display` command to select a stock icon or one staged with `icon`. To combine items, use each generated DBC as the input for the next command, then place the final DBC at `stage/DBFilesClient/ItemDisplayInfo.dbc` before packing. Set each test server item's `displayid` to its corresponding new ID. Inspect the result on the intended characters in idle, attack and run animations.

## Inventory icons

Build 12340 reads the bag icon from the primary inventory icon field in the weapon’s `ItemDisplayInfo.dbc` row. To use an existing client icon, append its basename (for example `INV_Sword_08`) to the `display` command. The existing texture is already in the client.

For custom art, prepare a separate square icon TEX. After running `weapon`, use the following commands in place of the `display` and `pack` commands above. Choose a basename unused by the client and other patches. The DBC stores the bare name and the MPQ contains `Interface/Icons/INV_TestBlade.blp`. The exporter keeps the source dimensions. It expects one complete icon per image.

```sh
bin/wswrath icon bag-icon.tex stage INV_TestBlade
bin/wswrath display /path/to/ItemDisplayInfo.dbc 563 990001 TestBlade stage/DBFilesClient/ItemDisplayInfo.dbc INV_TestBlade
bin/wswrath pack stage patch-W.MPQ
```

## Supported formats

| Component | Current scope |
| --- | --- |
| WildStar archives | v1 PACK, v1 AIDX, v2 AARC. Stored, zlib, and LZMA members. |
| M3 input | v100. One selected section with local 16-bit triangle indices, float32 or signed fixed-point positions, and half-float UV0. |
| Geometry | Reads the source mesh in its stored pose, maps XYZ to Wrath X/−Z/Y and rebuilds area-weighted normals. Attachment exports can fit against a donor. The body baker transfers diffuse color and alpha in the target UV layout. |
| TEX input | v3 2D power-of-two BGRA, BC1/BC2/BC3 (DXT1/3/5) and WildStar JPEG-family modes 0–2. The D entropy decoder handles constant channels, per-channel quality and mode 0 chroma subsampling. JPEG inputs are limited to 4096 pixels per side. |
| Wrath output | MD20 v264, a single SKIN profile, one rigid root bone and one opaque diffuse material. Bones, animations, particles, material layers and normal maps from the source are outside this first version. |
| BLP2 | Preserves source BGRA or DXT blocks. Full native chains are reordered largest first. Partial native chains export the highest resolution alone. JPEG-family inputs decode to BGRA. When the source has mips, smaller levels are regenerated from the largest image using a box filter. |
| Packaging | Deterministic, uncompressed MPQ v0 with a listfile and neutral locale. Package a dedicated staging directory. |

## Verification

```sh
dub build --build=release
python3 tests/test_cli.py -v
```

The integration tests generate original M3, TEX, DBC and archive fixtures. They exercise both position encodings, a nonzero mesh selection, texture mip order, JPEG channel modes and a grayscale ramp checked against libjpeg, malformed inputs, display-ID collisions, all three archive codecs and deterministic MPQ output. Set `SMPQ` to an installed StormLib `smpq` executable to also unpack the generated MPQ and compare every staged file byte for byte. Armor tests cover slot bindings, rigid attachments, skin section selection, landmark and bounds fitting, texture coordinates, transparency, compressed diffuse sampling, and malformed inputs. In-game rendering and animation clearance require a client test.

The Linux viewer integration test launches a private X server, picks vertices in both panes, checks that the visible markers move, copies the fit and verifies the socket positions in the CLI export. Build both configurations first, then run `python3 tests/test_viewer.py -v` with Xvfb, xclip, Pillow and python-xlib installed. Set `XVFB` to an alternate Xvfb executable if needed.

## Format references

- [NexusVault WildStar binary templates](https://github.com/MarbleBag/NexusVault-Java/tree/main/docs/binary-templates)
- [WoW M2](https://wowdev.wiki/M2), [SKIN](https://wowdev.wiki/M2/.skin) and [BLP](https://wowdev.wiki/BLP)
- [Build-specific ItemDisplayInfo schema](https://github.com/wowdev/WoWDBDefs/blob/master/definitions/ItemDisplayInfo.dbd)
- [Character component folders and texture lookup](https://corepunch.github.io/open-realm/games/world-of-warcraft/m2-and-character-display/#component-texture-slots)
- [MPQ format](https://www.zezula.net/en/mpq/mpqformat.html)

The armor preview tests exercise pivot rotation, hierarchical transforms, skin weights and moving surface intersections. Run `python3 -m unittest discover -s tests -v` for the full suite. Set `WSWRATH_CHARACTERS` to a prepared character library to exercise all 20 character variants and all five motions.
