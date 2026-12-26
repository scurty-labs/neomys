# 14 — Assets and fonts

> **What it is.** Loading geometry from OBJ/MTL and core glTF 2.0/GLB files (merged or per-material),
> loading images as textures, the built-in 3×5 fallback font, runtime TrueType faces, and baked
> BMFont text atlases. This is the boundary between files on disk and the handles the renderer draws.

## What it does

### OBJ geometry

Two loaders, one format:

```v
mesh := neomys.load_obj('assets/statue.obj')!          // LitMesh, all faces merged
mut handle := renderer.upload_lit_mesh(mesh)!
```

`load_obj` parses positions, optional UVs and normals, triangulates polygonal faces as a fan, and
returns one `LitMesh`. Materials are ignored — every face gets the same texture.

```v
model := neomys.load_obj_model('assets/tree.obj')!     // ObjModel, split by usemtl
for part in model.parts {
	println('${part.material}  ${part.texture}  ${part.mesh.indices.len / 3} tris')
}
```

`ObjModel` keeps the material groups and their PBR data:

```v
pub struct ObjMaterial {
pub mut:
	base_color      [4]f32
	metallic        f32
	roughness       f32
	emissive        [3]f32
	base_color_map  string // map_Kd
	normal_map      string // norm / map_Bump
	metal_rough_map string // combined ORM (one map or map_Pr/map_Pm sharing a file)
	roughness_map   string // map_Pr
	metallic_map    string // map_Pm
	occlusion_map   string // map_Ao
	emissive_map    string // map_Ke
}

pub struct ObjPart {
pub:
	material string   // usemtl name
	texture  string   // map_Kd basename, '' when untextured (compatibility alias)
	desc     ObjMaterial
	mesh     LitMesh
}

pub struct ObjModel {
pub:
	parts []ObjPart
}
```

Every map name is a **basename**, not a resolved path; join it with the OBJ's directory yourself.
`part.desc.material_desc()` copies the factors into a `MaterialDesc`; set the optional texture
handles on that description after loading the maps. `part.pbr_mesh()` converts the part's `LitMesh`
to `PbrMesh`. A group exists per `usemtl`, so bark and leaves can bind
different textures (and the leaves can use the alpha-tested pipeline).

`map_Pr` and `map_Pm` name the roughness and metallic maps. If both name the same file, or if
only one is present, `metal_rough_map` holds that basename and `gfx.prepare_obj_model` loads it
directly as linear combined ORM data (`G` roughness, `B` metallic). If they name different files,
`metal_rough_map` is empty; `gfx.prepare_obj_model` decodes both as linear images and packs them
into one ORM image (`G` roughness, `B` metallic, `R` white).

`gfx.prepare_obj_model` and `gfx.Draw.load_model` resolve all OBJ PBR maps next to the OBJ file:
base colour (`map_Kd`) and emissive (`map_Ke`) decode as sRGB; normal (`norm`/`map_Bump`), ORM,
occlusion (`map_Ao`) and packed metallic/roughness maps decode as linear. Missing map files are
skipped, and the renderer uses its neutral defaults. `neomys.load_obj_model` only parses the names
and factors; it does not read image files.

`parse_obj(text string) !LitMesh` and `parse_obj_model(text, mtl_text) !ObjModel` are the
file-free entry points — useful for `$embed_file` builds, tests, or assets fetched over the network.

Limits: OBJ only. No FBX, animations or skinning; an `ObjModel` is a list of static meshes.

### glTF 2.0 and GLB

`gltf.v` is the core PBR asset path. It loads indexed or non-indexed triangle primitives, PBR
metallic-roughness factors, alpha mode/cutoff, double-sided materials, node transforms and all five
core texture slots:

```v
model := neomys.load_gltf('assets/robot.glb')!
for mesh in model.meshes {
	for primitive in mesh.primitives {
		mut handle := renderer.upload_pbr_mesh(primitive.mesh)!
		material := if primitive.material >= 0 {
			model.materials[primitive.material]
		} else {
			neomys.GltfMaterial{}
		}
		// Resolve material.*_texture.index through model.textures/images, upload the
		// image bytes with load_texture_file or load_texture_memory, then build
		// MaterialDesc from material factors and TextureHandles.
		println('${mesh.name} ${handle.index_count} indices ${material.name}')
	}
}
```

`GltfModel` exposes `meshes`, `materials`, `images`, `textures`, `samplers`, `nodes` and the default
scene `roots`. A `GltfNode.transform` is the node's world transform, `GltfNode.local` is its local
transform and `GltfNode.parent` is its parent node index (-1 for a root). Images are decoded only when
the caller uploads them, so the loader can handle both `.gltf` files with external paths and `.glb`
files whose images and buffers live inside the container. Use `load_texture_memory(image.data,
label, options)` for embedded images and choose `srgb: true` only for base colour and emissive maps.

Each `GltfTextureInfo` has a `transform` (`TextureTransform`) with the effective `uv_set` (0 or 1) and
the `KHR_texture_transform` offset, rotation and scale. The extension's `texCoord` overrides the
slot's `texCoord` when present, and `KHR_texture_transform` may appear in `extensionsRequired`.
`GltfMaterial.material_desc()` copies the five transforms into `MaterialDesc`, so the standard PBR
shader samples each map with its own UV set and transform. Primitives that use TEXCOORD_1 load it
into `PbrVertex.uv1`; a primitive whose material selects that set must provide the attribute.

`GltfMaterial` also carries `emissive_strength` (`KHR_materials_emissive_strength`), `transmission`
(`KHR_materials_transmission`) and `ior` (`KHR_materials_ior`). `material_desc()` copies all three:
the standard PBR shader multiplies emissive by the strength, a positive transmission selects the
blended PBR pipeline, and the IOR drives the dielectric specular F0. Transmission is an
alpha-blended approximation (no refraction) and blended draws are not sorted.

`parse_gltf(text, base_dir)` and `parse_glb(bytes)` are the file-free entry points. Buffers may be
data URIs, external `.bin` files or the GLB BIN chunk; images may be data URIs, external files or
bufferViews with a `mimeType`. Samplers accept the four mipmap `minFilter` modes as well as
nearest/linear; each reduces to its base filter because textures always sample mips with linear
interpolation at a LOD-derived level.

BufferViews may use `EXT_meshopt_compression`. `meshopt.v` decodes `ATTRIBUTES`, `TRIANGLES` and
`INDICES` views, including the OCTAHEDRAL, QUATERNION, EXPONENTIAL and COLOR filters, without a
native library. Required `KHR_mesh_quantization` accessors are accepted, and a meshopt fallback
buffer whose bytes are intentionally absent (the usual `gltfpack` output) is not treated as a
missing buffer. The compressed views are decoded once while the model loads; the rest of the
loader and renderer only see ordinary buffer views.

`KHR_texture_basisu` redirects a texture to a KTX2 image (`texture.basisu` is true and `source`
is the KTX2 image). Upload that image with `load_texture_ktx2`; KTX2 supplies the BC1/BC5/BC7
format and the mip chain. Basis Universal KTX2 files (ETC1S/BasisLZ and UASTC) are transcoded to
BC7 by the vendored Basis transcoder; zstd and zlib supercompression still need decompression and
are rejected with a clear error.

Sparse accessors are supported, including accessors without a base bufferView: the loader applies
the sparse indices and values after reading the base elements. Animation clips are parsed for
translation/rotation/scale and morph weight channels (LINEAR, STEP and CUBICSPLINE) into
`GltfAnimation` and can be sampled with `to_clip()`/`AnimClip`; CUBICSPLINE keys keep their Hermite
tangents, and `AnimClip.sample_weights` returns every target weight.

Morph targets (`POSITION`, `NORMAL` and `TANGENT` deltas), skinning (`JOINTS_0`/`WEIGHTS_0`,
`skins`, inverse bind matrices and node `skin`) and node/mesh default weights are parsed into
`GltfPrimitive`, `GltfMesh`, `GltfNode` and `GltfModel.skins`. `GltfPrimitive.evaluated_mesh`
applies morph weights and `GltfPrimitive.skinned_mesh` adds linear blend skinning with matrices from
`GltfSkin.joint_matrices`. `gfx.Draw.load_model` evaluates the default/rest pose, using node weights
over mesh weights, and uploads skinned meshes in world space with an identity part transform.
`gfx.prepare_gltf_model` does the parsing, evaluation and image decoding without a renderer;
`gfx.prepare_obj_model` does the same for disk OBJ files. `gfx.Draw.upload_model` uploads a
prepared model on the renderer thread, and `gfx.Draw.load_model` / `gfx.Draw.load_model_memory`
combine preparation with upload.
`gfx.Model` keeps node locals/parents, clips, skins and sockets; `gfx.new_model_animator` plays
clips, edits node transforms and morph weights, evaluates skinning and exposes sockets at runtime
through `gfx.Draw.draw_model_animated`, while `gfx.Draw.draw_model` stays at the rest pose.
The animator also reports current-pose bounds and base transform and builds animated shadow
casters through `gfx.Draw.model_shadows_animated`. Advance animators with the run clock so slow
motion applies: pass the fixed `dt` from `game.update`, or `ctx.time.delta` from `game.draw`.
`KHR_materials_clearcoat` is parsed into `GltfMaterial`, copied to `MaterialDesc` and rendered with
direct and image-based specular clearcoat, including its factor, roughness and normal maps.
Textures use TEXCOORD_0/1; texCoord sets above 1 are rejected, and a missing TEXCOORD_1 is reported
when a material selects it.

`shrew/neomys-examples/pbr/ship.v` is a complete viewer for the exported ship: it uploads the embedded textures, applies
both PBR materials and orbits the hull with A/D, +/- zoom and Space. The shipped `spaceship.glb` has
meshopt-compressed geometry (about 16.8 MB versus 31.3 MB for the source) and loads directly through
the normal `load_gltf` path. `spaceship_source.glb` is kept beside it for the render-equivalence test.
The shipped file was regenerated with meshoptimizer 1.3's `gltfpack -cc -noq -km -kn -ke`; `-noq`
keeps the original float attributes instead of quantizing them, so the decoded geometry can be
compared exactly. Run the viewer with `v run ship.v`, or
`xvfb-run -a ./ship_viewer --capture ship.ppm --frames 90` to save a frame instead of opening an
interactive window.

```mermaid
flowchart LR
  subgraph Disk["Disk"]
    O["chair.obj"]
    M["chair.mtl"]
    T["wood.png"]
  end
  subgraph Load["Load (setup)"]
    L["load_obj_model"]
    P["ObjPart list<br/>material · texture · LitMesh"]
    U["upload_lit_mesh"]
    X["load_texture_file"]
  end
  subgraph Frame["Frame"]
    D["draw_lit_handle_textured"]
  end
  O --> L
  M --> L
  T --> X
  L --> P
  P --> U
  U --> D
  X --> D

  classDef actor fill:#E0F2FE,stroke:#0369A1,color:#0C4A6E;
  classDef control fill:#F5F3FF,stroke:#7C3AED,color:#4C1D95;
  classDef runtime fill:#DCFCE7,stroke:#16A34A,color:#14532D;
  classDef data fill:#FEF3C7,stroke:#D97706,color:#78350F;
  class O,M,T actor;
  class L,P control;
  class U,X,D runtime;
```

### Textures

```v
mut wood := renderer.load_texture_file('assets/wood.png', neomys.TextureOptions{
	filter:  .linear
	wrap:    .repeat
	mipmaps: true
	srgb:    true
})!

// Embedded glTF/GLB image bytes, or any image already in memory.
mut embedded := renderer.load_texture_memory(image_data, 'robot/albedo', neomys.TextureOptions{
	srgb: true
})!
```

PNG, JPEG, TGA and BMP through stb_image. Formats, filtering, wrapping, mip generation and sRGB are
covered in [chapter 04](04-textures-and-targets.md). Radiance RGBE `.hdr` files are environment
data, not ordinary textures: load them with `renderer.load_environment_hdr(path, settings)`, which
decodes the radiance, runs the GGX prefilter and returns an `Environment` handle.

The asset-specific rules are:

* resolve paths against the **process working directory** (the binary's CWD, not the source file);
* load during setup or stream with `stream_texture` ([chapter 09](09-streaming-and-async.md));
* `srgb: true` for colour maps, leave it off for masks and data;
* OBJ MTL basenames often differ in case from the files on disk — check `os.exists` and fall back.

### The bitmap font

The renderer fonts are in `neomys.font`; import it as `nfont`.

```v
import neomys.font as nfont

mut font := nfont.create_bitmap_font(mut renderer)!
defer {
	renderer.destroy_texture(mut font.texture) or {}
}
font.draw_text(mut renderer, 24, 24, 2.0, 'SCORE 1200', [f32(1), 0.9, 0.6, 1.0]!)!
width := font.text_width('SCORE 1200', 2.0)
```

Facts that matter:

* glyphs are **3×5 pixels** in 4×6 cells, 48 of them: `A–Z`, `0–9`, then `. , : - / % = _ ( ) * +`;
* lowercase input is folded to uppercase;
* any other character (space, unicode, a symbol outside that set) advances the cursor with no ink;
* `text_width` is `text.len * 4 * scale` — it counts every byte, including spaces;
* the font binds its own atlas as the 2D texture, so call `set_texture` again before a textured rect;
* drawing goes through the 2D batch: call it inside an open view frame (`begin_view` … `end_view`), after 3D.

The built-in font has no loading, kerning, or Unicode. It stays the fallback when no asset is
available. The bundled default TrueType face is DejaVu Sans at a 7 px design size, with a 5 px cap
and a 6 px line step in bitmap mode. `nfont.load_default_text_font` loads it in bitmap mode;
`nfont.load_default_text_font_dynamic`, `gfx.Draw.load_default_font` and
`gfx.Draw.load_default_dynamic_font` load the same 7 px design grid and 6 px line step in dynamic
SDF mode (its 64 px source bake measures a cap close to 5 px). The font file and its license are in
`neomys/assets/fonts/`.

### Runtime TrueType faces

TrueType support has two layers, both inside Neomys. `neomys.font.core` opens a TTF/OTF through
FreeType, bakes the requested charset into coverage bitmaps, measures text, wraps words and
calculates alignment positions. It never creates a texture and never draws. `neomys.font` has two
atlas modes: bitmap mode packs coverage into one padded RGBA atlas, and dynamic mode builds one
single-channel R8 signed-distance field atlas. Both upload one texture and draw cached glyph quads
through the 2D batch. All renderer-specific font code is in `neomys.font`. Existing Shrew code can
keep importing `shrew.font`; it is a thin compatibility wrapper that re-exports `neomys.font.core`.

```v
import neomys.font as nfont
import neomys.font.core as font

mut settings := nfont.Settings{
	face: font.Settings{
		path:        'shrew/neomys/assets/fonts/DejaVuSans.ttf'
		pixel_size:  22.0
		hinting:     .light
		line_height: 26.0
		tab_width:   4.0
	}
	atlas_size:    1024
	atlas_padding: 2
	mode:          .dynamic
}
mut face := nfont.load(mut renderer, settings)!
face.draw_text(mut renderer, 32, 32, 1.0, 'TrueType text', [f32(0.9), 0.95, 1.0, 1.0]!)!
width := face.text_width('TrueType text', 1.0)
metrics := face.metrics()
```

`font.Settings` controls the face: `path`, `pixel_size`, `hinting`, `charset`, `letter_spacing`,
`line_spacing`, `line_height` and `tab_width`. `charset` is baked at load, so a new character set,
size or hinting mode needs another face. `line_height` overrides the face line height in pixels;
`line_spacing` then multiplies it. `nfont.Settings` adds `mode`, `atlas_size`, `atlas_padding` and
`supersample` because those are renderer choices. In bitmap mode `atlas_padding` is in design
pixels and scales with `supersample`; in dynamic mode it is in source-atlas pixels with a minimum
of 1.

**Bitmap mode (default).** `mode = .bitmap` packs RGBA coverage at `pixel_size`. `supersample`
(1..8) bakes glyphs at `pixel_size * supersample`, scales drawing and metrics back by the same
factor, and enables mipmaps on the atlas. Hints apply at the bake size, so spacing can differ by a
few percent and wrap points can shift slightly. `load_default_text_font` and `default_settings()`
use this path.

**Dynamic mode (sharp runtime scaling).** `mode = .dynamic` is the recommended choice when text is
drawn at different scales at runtime. It bakes the outline once at a 64 px source size (or
`pixel_size` when larger), converts each glyph's coverage to a signed-distance field with a 4 px
spread, and packs the fields into one R8 atlas. Partial edge coverage refines the field to
subpixel precision. Dynamic mode raises `atlas_size` to at least 1024 and uses linear filtering
with clamp wrapping and no mipmaps. At draw time the fragment shader reads the stored distance
and uses screen-space derivatives (`fwidth`) with a UV-derived slope floor to keep a linear
antialias ramp about one pixel wide; the floor keeps strokes near one pixel wide
antialiased even when they fall between pixel centers. At extreme minification the ramp clamps to
the field range so background texels stay transparent. Glyph quads share the 2D batch with
rectangles and other textured quads; one
cached `PipelineKind.sdf_text` pipeline handles the whole run, and `Renderer.draw_sdf_quad` selects
it. Changing the runtime scale needs no rebake, no atlas update and no extra atlas memory. Select it
with `settings.mode = .dynamic`, `nfont.default_dynamic_settings()`, `nfont.load_default_dynamic`
or `nfont.load_default_text_font_dynamic`. The built-in `BitmapFont` and BMFont `.fnt` atlas path
are separate and stay available unchanged. The `font_quality` example measures the draw cost of
the same text block through both modes in an offscreen target and shows the median CPU record time
and frame submit/wait time in the sheet and on stdout.

`wrap_text` breaks to a column width, `text_height` measures explicit lines and
`wrapped_text_height` measures wrapped lines. `HAlign` and `VAlign` place lines and the block. The
renderer draws them with `draw_text`, `draw_text_tracked`, `draw_text_aligned`, `draw_text_wrapped`
and `draw_text_wrapped_aligned`. `text_width_tracking` measures one-off letter spacing.

The Shrew `Config.font` is an `nfont.Settings`; leave its path empty to use the bundled face in
dynamic mode, or set `face.path` to choose another default face for `Draw.text` and `Draw.text_scaled`.

The `gfx` facade wraps the common path: `Draw.load_default_font`,
`Draw.load_default_dynamic_font`, `Draw.load_font`, `Draw.load_active_font`,
`Draw.draw_font_text`, `Draw.draw_font_text_tracked`, `Draw.draw_font_text_aligned`,
`Draw.draw_font_text_wrapped`, `Draw.draw_font_text_wrapped_aligned`, `Draw.font_text_width`,
`Draw.font_line_height`, `Draw.font_wrapped_height`, `Draw.text_line_box_scaled` and
`Draw.text_ink_vertical_bounds_scaled`. `text_line_box_scaled` gives the active line height and
cap-top anchor offset used to align fallback `Draw.text_scaled` text with loaded faces. Pass `nfont.Settings` with
`mode: .dynamic` to `Draw.load_font` or `Draw.load_active_font` to select dynamic scaling.
Shrew's default face and `Draw.load_default_font` use the bundled face in dynamic mode.
`Draw.destroy_font` releases the atlas and face.

Kerning comes from the legacy `kern` table; a font with only GPOS kerning will draw without those
pairs. A face owns one FreeType object and one atlas and is not safe to share between threads. The
C shim (`neomys/font/core/freetype_shim.c`) keeps FreeType struct layouts out of V; the module
links the system FreeType library and needs the development headers (`libfreetype-dev` on
Debian/Ubuntu). `shrew.font` contains no shim of its own.

### Baked BMFont atlases

Authored faces come in as a BMFont text `.fnt` plus one or more PNG pages. The bake tool lives with
the game (`tools/bake_font.py`): it rasterizes a TTF through Pillow/Raqm, measures real advances and
kerning pairs with the shaper, and pads every glyph cell so linear filtering and mipmaps do not
bleed between glyphs. Pages hold glyph coverage, so drawing is a tinted 2D batch quad per glyph.

```v
import neomys.font as nfont

mut font := nfont.load_font_atlas(mut renderer, 'assets/fonts/rajdhani-bold-32.fnt')!
defer {
	font.destroy(mut renderer) or {}
}
// y is the top of the line box; glyphs are placed by their baked offsets.
font.draw_text(mut renderer, 24, 24, 1.0, 'SCORE 1200', [f32(1), 0.9, 0.6, 1.0]!)!
width := font.text_width('SCORE 1200', 1.0)
metrics := font.metrics() // line_height, base, cap_top, cap_height
```

Facts that matter:

* **Multiple pages.** Each `page` line names its file by page id; glyphs pick their page with
  `page=N`. Every page must have the `scaleW * scaleH` size from the `common` line;
* **Channel-encoded glyphs.** `chnl` selects the page channel with the glyph coverage: 1=blue,
  2=green, 4=red, 8=alpha, and 15 selects the glyph channel described by `alphaChnl`, `redChnl`,
  `greenChnl` and `blueChnl` (typically alpha for white pages). Packed pages store glyphs in
  different channels of the same rectangle. The loader uploads one white texture with coverage in
  alpha for each page/channel pair a glyph uses, so drawing stays a tinted quad and UVs do not
  change;
* **`y` is the top of the line box.** Use `metrics().cap_top` to align capital letters to a known
top edge, as the game's `UiFont` does;
* **Real metrics.** `text_width` uses advances plus kerning and returns the widest line; newlines
  split lines; control characters are ignored. A missing glyph falls back to `?` when the
  atlas includes one (the bake tool always does); otherwise that codepoint is skipped;
* **Kerning** comes from the bake tool, which measures shaped pairs (`AV`, `To`, ...) rather than
  trusting a table. `.fnt` pairs are stored per codepoint pair;
* **Filtering.** The page textures are uploaded linear with mipmaps and clamp wrapping. `srgb`
  stays off: glyph coverage is data, not colour;
* **Texture binding.** `draw_text` binds each glyph's page texture as the 2D texture; re-bind your
  own before a textured rect;
* **Loading is blocking**, like every other texture load: do it during setup or stream the pages.
* `load_font_atlas_memory(fnt_text, png_bytes, label)` handles embedded single-page atlases and
  `load_font_atlas_memory_pages(fnt_text, png_bytes_by_page, label)` handles multi-page atlases;
  `parse_font_atlas` measures without a Renderer (tests and layout tooling).


## The API

| Function | Purpose |
| --- | --- |
| `load_obj(path) !LitMesh` | merged geometry |
| `parse_obj(text) !LitMesh` | from a string |
| `load_obj_model(path) !ObjModel` | material groups, MTL factors and map basenames |
| `parse_obj_model(text, mtl_text) !ObjModel` | from strings |
| `part.pbr_mesh() PbrMesh` | LitMesh conversion to the compact PBR vertex layout |
| `material_desc() MaterialDesc` | copy OBJ factors into a material description |
| `MaterialCache` | share one material across repeated material groups |
| `load_gltf(path) !GltfModel` | core glTF 2.0 with external assets |
| `parse_gltf(text, base_dir) !GltfModel` | glTF JSON from a string |
| `parse_glb(bytes) !GltfModel` | binary glTF from memory |
| `material.material_desc() MaterialDesc` | copy glTF factors and render state into a material description |
| `load_texture_file(path, options) !Texture` | PNG/JPEG/TGA/BMP |
| `load_texture_memory(data, label, options) !Texture` | image bytes, including embedded glTF/GLB images |
| `load_environment_hdr(path, settings) !Environment` | Radiance RGBE equirectangular IBL |
| `nfont.create_bitmap_font(mut r) !nfont.BitmapFont` | 3×5 fallback atlas |
| `bitmap.draw_text(mut r, x, y, scale, text, color) !` | built-in font, line-box top at y |
| `bitmap.text_width(text, scale) f32` | built-in width: four pixels per byte |
| `font.load(settings) !font.Font` | bake TrueType coverage without a renderer |
| `font.measure(settings) !font.Metrics` | size metrics without baking glyphs |
| `nfont.load(mut r, settings) !nfont.Font` | pack bitmap coverage or a dynamic SDF atlas |
| `nfont.default_dynamic_settings() nfont.Settings` | bundled HUD settings with dynamic mode |
| `nfont.load_default_dynamic(mut r) !nfont.Font` | bundled HUD face with SDF runtime scaling |
| `nfont.load_default_text_font_dynamic(mut r) !nfont.TextFont` | bundled HUD wrapper with SDF runtime scaling |
| `renderer.draw_sdf_quad(texture, ...) !` | SDF-textured quad in the 2D batch |
| `draw.load_default_font() !` | load the bundled 7 px default face with dynamic SDF scaling |
| `draw.load_default_dynamic_font() !` | alias for `load_default_font` |
| `draw.load_font(settings) !nfont.Font` | load any TrueType face through Draw |
| `face.draw_text(mut r, x, y, scale, text, color) !` | TrueType face, line-box top at y |
| `face.draw_text_tracking(..., spacing) !` | face with extra letter spacing |
| `face.text_width(text, scale) f32` | advances plus kerning |
| `face.wrap_text(text, max_width, scale) []string` | word wrap; explicit newlines stay, long words split |
| `face.text_height(text, scale) f32` | explicit-line block height |
| `face.wrapped_text_height(text, max_width, scale) f32` | wrapped block height |
| `face.draw_text_aligned(...) !` | horizontal and vertical alignment in a box |
| `face.draw_text_wrapped(...) !` | wrap to a width, draw from the top-left |
| `face.draw_text_wrapped_aligned(...) !` | wrap and align each line and the line block |
| `face.metrics() font.Metrics` | line height, ascender, descender, cap height |
| `face.destroy(mut r) !` | releases the atlas and TrueType face |
| `nfont.parse_font_atlas(text) !nfont.FontAtlasData` | parse and measure without a renderer |
| `nfont.load_font_atlas(mut r, path) !nfont.FontAtlas` | `.fnt` plus its page PNGs |
| `nfont.load_font_atlas_memory(mut r, fnt, png, label) !nfont.FontAtlas` | embedded single-page atlas |
| `nfont.load_font_atlas_memory_pages(mut r, fnt, pages, label) !nfont.FontAtlas` | embedded multi-page atlas |
| `font.draw_text(mut r, x, y, scale, text, color) !` | atlas glyphs, line-box top at y |
| `font.text_width(text, scale) f32` | advances plus kerning, widest line |
| `atlas.metrics() nfont.FontMetrics` | line height, base, cap top/height |
| `font.destroy(mut r) !` | releases the page textures |

Types: `LitMesh`, `ObjModel`, `ObjPart`, `ObjMaterial`, `GltfModel`, `GltfMesh`, `GltfPrimitive`,
`GltfMaterial`, `GltfImage`, `GltfTexture`, `GltfSampler`, `GltfNode`, `MaterialCache`, `Texture`,
`TextureOptions`, `nfont.BitmapFont`, `nfont.FontAtlas`, `nfont.FontAtlasTexture`,
`nfont.FontAtlasData`, `nfont.FontChannel`, `nfont.FontGlyph`, `nfont.FontMetrics`,
`font.Font`, `font.Settings`, `font.Metrics`, `font.Glyph`, `font.Hinting`, `font.HAlign`,
`font.VAlign`, `nfont.Font`, `nfont.Settings`, `nfont.FontMode`.

## A real-world example: an OBJ viewer that copes with real files

Point it at an OBJ; it loads the material groups, resolves their textures next to the file, fits the
model into a unit view, and lights it. Missing textures fall back to white, so a broken MTL never
stops the viewer.

```v
module main

import math
import neomys
import os
import time

fn fit_transform(model neomys.ObjModel) neomys.Mat4 {
	mut lo := [f32(1e9), 1e9, 1e9]!
	mut hi := [f32(-1e9), -1e9, -1e9]!
	for part in model.parts {
		for v in part.mesh.vertices {
			for axis in 0 .. 3 {
				if v.pos[axis] < lo[axis] {
					lo[axis] = v.pos[axis]
				}
				if v.pos[axis] > hi[axis] {
					hi[axis] = v.pos[axis]
				}
			}
		}
	}
	extent := math.max(math.max(hi[0] - lo[0], hi[1] - lo[1]), hi[2] - lo[2])
	if extent <= 0.0001 {
		return neomys.mat4_identity()
	}
	scale := 2.2 / extent
	// Scale is applied after centring: mul(scale, translate(-centre)).
	return neomys.mat4_mul(neomys.mat4_scale(scale, scale, scale),
		neomys.mat4_translate(-(lo[0] + hi[0]) * 0.5, -(lo[1] + hi[1]) * 0.5,
			-(lo[2] + hi[2]) * 0.5))
}

fn load_part_textures(mut renderer neomys.Renderer, model neomys.ObjModel,
	obj_path string) ![]neomys.Texture {
	mut textures := []neomys.Texture{cap: model.parts.len}
	for part in model.parts {
		mut loaded := false
		if part.texture != '' {
			path := os.join_path(os.dir(obj_path), part.texture)
			if os.exists(path) {
				textures << renderer.load_texture_file(path, neomys.TextureOptions{
					mipmaps: true
					srgb:    true
				})!
				loaded = true
			}
		}
		if !loaded {
			// 1x1 white: untextured material still goes through the textured pipeline.
			textures << renderer.create_texture(1, 1, []u8{len: 4, init: u8(255)})!
		}
	}
	return textures
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	obj_path := if os.args.len > 1 { os.args[1] } else { 'assets/chair.obj' }
	model := neomys.load_obj_model(obj_path)!
	if model.parts.len == 0 {
		return error('${obj_path} has no material groups')
	}

	mut window := neomys.create_sdl_window('obj viewer', 1100, 620)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.08), 0.09, 0.11, 1.0]!
	})!
	mut parts := []neomys.LitMeshHandle{cap: model.parts.len}
	for part in model.parts {
		parts << renderer.upload_lit_mesh(part.mesh)!
	}
	mut textures := load_part_textures(mut renderer, model, obj_path)!
	defer {
		for mut texture in textures {
			renderer.destroy_texture(mut texture) or {}
		}
		for mut part in parts {
			renderer.destroy_lit_mesh(mut part) or {}
		}
	}
	placement := fit_transform(model)
	frame_view.set_ambient([f32(0.22), 0.24, 0.28]!)
	frame_view.set_light([f32(-0.4), -1.0, -0.45]!, [f32(1.0), 0.96, 0.88]!)!

	mut controller := neomys.CameraController{
		angle:  0.7
		height: 1.6
		radius: 5.5
		target: [f32(0.0), 0.0, 0.0]!
		fov_y:  f32(math.radians(50))
		near:   0.1
		far:    60.0
	}
	mut last := time.now()
	for {
		if !window.poll() {
			break
		}
		now := time.now()
		dt := f32(time.since(last).microseconds()) / 1_000_000.0
		last = now
		if window.width == 0 || window.height == 0 {
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}
		controller.update_sdl(window, dt)
		camera := controller.camera()
		aspect := f32(renderer.width) / f32(renderer.height)
		vp := neomys.mat4_mul(camera.projection(aspect), camera.view())
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		for i, part in parts {
			// Borrow for this call; the array owns the texture.
			texture := textures[i]
			renderer.draw_lit_handle_textured(part, placement, vp, &texture)!
		}
		renderer.end_view(mut frame_view)!
	}
	println('loaded ${model.parts.len} material groups from ${obj_path}')
}
```

Expected: the model centred and scaled to fit, textured where the MTL points at a real file, plain
white where it does not, lit by one directional light, and orbitable with the turntable controls.
The `material groups` line proves the split worked.

If your OBJ has alpha-tested leaves, swap the draw for
`draw_lit_handle_textured_masked(part, placement, vp, &textures[i])!` and set
`frame_view.set_alpha_cutoff(0.5)!` before the frame.

## Rules and gotchas

* **Paths are relative to the process CWD**, not to the `.v` file. Run examples from the project
  root or resolve with `os.dir(os.executable())`.
* **OBJ has no units.** The fit transform exists because a chair might be 0.9 m and a statue 240 m.
* **Normals come from the file.** An OBJ without `vn` records produces lit geometry with zero
  normals — it renders dark. Re-export with normals or write a normal generator.
* **The MTL basename is not a path.** Case mismatches and subdirectories are your job.
* **Textures are not reloaded on file change.** There is no hot reload; call
  `update_texture`/`load_texture_file` and replace the value.
* **The built-in font is ASCII uppercase.** Lowercase is folded; punctuation is blank. Baked
  atlases keep case and punctuation.
* **`nfont.BitmapFont.text_width` counts bytes.** `'A B'` is five advances. `nfont.FontAtlas.text_width` uses
  real shaped advances.
* **The font steals the active 2D texture.** Re-bind yours after `draw_text`.
* **Destroy textures and lit meshes before the renderer.**

Next: [API reference](15-api-reference.md) — the generated, exhaustive signature list for everything
in this chapter and the rest of the module.