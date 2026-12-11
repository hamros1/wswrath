# WildStar to Wrath

A D command-line toolkit for converting a rigid WildStar weapon mesh and a diffuse texture into a WoW 3.3.5a (build 12340) client patch. The executable reads WildStar PACK indexes and archives, exports M2, SKIN and BLP2 files, adds a weapon display to a copy of the active client DBC, and packages a staging directory as MPQ v0.

## Build and inspect

Build on 64-bit Linux with DMD, DUB and zlib development files. Install xz-utils to read LZMA archive members. Building the project uses the D standard library and system zlib.

```sh
dub build --build=release
bin/wswrath --help
bin/wswrath list /path/to/ClientData.index weapon
bin/wswrath inspect /path/to/ClientData.index /path/to/ClientData.archive 'Art/path/from/list.m3'
```

For a TEX member, the same inspector prints its size, mip count, format and JPEG-family flag. For an M3, it prints zero-based mesh numbers, vertex and index counts, material selector numbers and the model's referenced texture paths. Choose the visible mesh and its diffuse texture. A slash or backslash is accepted in archive member paths. Archive reading uses a read-only mapping and decompresses one selected member. The member's digest must match the archive key.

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

The last two `weapon` arguments select the mesh and uniform scale. The model name must match in both commands. The generated DBC record uses the donor's inventory icon by default and keeps its visual effects. The model embeds the path to its own BLP. The `display` command rejects duplicate IDs, including collisions with existing custom appearances.

Place the finished MPQ in a test client's `Data` directory under an available patch name that loads after the DBC it extends. Point a test weapon's server-side `item_template.displayid` at the new display ID. The server-item executable from the preceding project handles custom item entries. The MPQ supplies the artwork. Check the drawn and sheathed model, grip, scale, bag icon, and a weapon-dependent ability in game.

`weapon` creates a fresh staging directory. To package several weapons, export each into its own directory, combine the `Item` trees under a common staging root, and feed the previous DBC output into each subsequent `display` invocation. Include only the final DBC in the archive. File-producing commands require fresh output filenames.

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
| Geometry | Bakes the source mesh in its stored pose, maps source XYZ to Wrath X/−Z/Y, keeps the source origin as the grip and rebuilds area-weighted normals. |
| TEX input | v3 2D power-of-two BGRA, BC1/BC2/BC3 (DXT1/3/5) and WildStar JPEG-family modes 0–2. The D entropy decoder handles constant channels, per-channel quality and mode 0 chroma subsampling. JPEG inputs are limited to 4096 pixels per side. |
| Wrath output | MD20 v264, a single SKIN profile, one rigid root bone and one opaque diffuse material. Bones, animations, particles, material layers and normal maps from the source are outside this first version. |
| BLP2 | Preserves source BGRA or DXT blocks. Full native chains are reordered largest first. Partial native chains export the highest resolution alone. JPEG-family inputs decode to BGRA. When the source has mips, smaller levels are regenerated from the largest image using a box filter. |
| Packaging | Deterministic, uncompressed MPQ v0 with a listfile and neutral locale. Package a dedicated staging directory. |

## Verification

```sh
dub build --build=release
python3 tests/test_cli.py -v
```

The integration tests generate original M3, TEX, DBC and archive fixtures. They exercise both position encodings, a nonzero mesh selection, texture mip order, JPEG channel modes and a grayscale ramp checked against libjpeg, malformed inputs, display-ID collisions, all three archive codecs and deterministic MPQ output. Set `SMPQ` to an installed StormLib `smpq` executable to also unpack the generated MPQ and compare every staged file byte for byte. In-game rendering and grip alignment require a client test.

## Format references

- [NexusVault WildStar binary templates](https://github.com/MarbleBag/NexusVault-Java/tree/main/docs/binary-templates)
- [WoW M2](https://wowdev.wiki/M2), [SKIN](https://wowdev.wiki/M2/.skin) and [BLP](https://wowdev.wiki/BLP)
- [Build-specific ItemDisplayInfo schema](https://github.com/wowdev/WoWDBDefs/blob/master/definitions/ItemDisplayInfo.dbd)
- [MPQ format](https://www.zezula.net/en/mpq/mpqformat.html)
