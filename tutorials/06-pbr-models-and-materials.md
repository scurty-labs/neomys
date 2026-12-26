# 06 — PBR models and materials

[← 05 Lighting and shadows](05-lighting-and-shadows.md) | [Tutorial index](README.md) | [07 Text and fonts →](07-text-and-fonts.md)

![Tutorial 06 preview: checkered copper cube](files/06-pbr/preview.png)

**What you will build.** A window with a turning copper cube. The cube comes from a small OBJ and
MTL file pair stored beside the tutorial program. A checkerboard base colour map, a warm key light,
a cool point fill, and a sky-based environment light it with the PBR (physically based rendering)
path.

PBR describes a surface with a few material values and optional texture maps:

| Value | Meaning | Typical range |
| --- | --- | --- |
| base colour | The colour of the surface, in linear RGB | `0..1` per channel |
| metallic | `0` is a dielectric (plastic, wood, ceramic). `1` is metal | `0..1` |
| roughness | `0` is mirror smooth. `1` is fully rough | `0..1` |
| emissive | Light the surface adds by itself | `0..1+` |
| maps | Optional textures for colour, roughness/metallic, normal, occlusion and emission | texture handles |

The complete program is in [`files/06-pbr/main.v`](files/06-pbr/main.v). Its two assets are
[`files/06-pbr/cube.obj`](files/06-pbr/cube.obj) and
[`files/06-pbr/cube.mtl`](files/06-pbr/cube.mtl).

## Before you start

You need the window and frame loop from chapter 01, the mesh and camera work from chapter 03, and
the texturing ideas from chapter 04. Chapter 05 explained lights, but this chapter uses only direct
lights plus an image-based environment, so you do not need a shadow map here.

The tutorial reads its assets from the current working directory first, then from the directory
that holds `main.v`. Both of these commands work:

```sh
# From the repository root:
v -d x11 -o /tmp/tutorial-06 shrew/neomys/tutorials/files/06-pbr/main.v
/tmp/tutorial-06

# Or from the asset directory:
cd shrew/neomys/tutorials/files/06-pbr
v -d x11 -o /tmp/tutorial-06 main.v
/tmp/tutorial-06
```

## Step 1: Make the model and material files

Create `cube.obj` beside `main.v`. It is a small cube with outward normals and UVs on every face.
The `mtllib` line tells the loader to read `cube.mtl`, and `usemtl` assigns the `GlazedCopper`
material to the faces.

```obj
# A small cube with per-face normals and UVs for the PBR tutorial.
mtllib cube.mtl
o CheckerCube
v -0.75 -0.75 0.75
v 0.75 -0.75 0.75
v 0.75 0.75 0.75
v -0.75 0.75 0.75
v 0.75 -0.75 -0.75
v -0.75 -0.75 -0.75
v -0.75 0.75 -0.75
v 0.75 0.75 -0.75
vt 0 1
vt 1 1
vt 1 0
vt 0 0
vn 0 0 1
vn 0 0 -1
vn -1 0 0
vn 1 0 0
vn 0 1 0
vn 0 -1 0
usemtl GlazedCopper
# Front (+Z)
f 1/1/1 2/2/1 3/3/1 4/4/1
# Back (-Z)
f 5/1/2 6/2/2 7/3/2 8/4/2
# Left (-X)
f 6/1/3 1/2/3 4/3/3 7/4/3
# Right (+X)
f 2/1/4 5/2/4 8/3/4 3/4/4
# Top (+Y)
f 4/1/5 3/2/5 8/3/5 7/4/5
# Bottom (-Y)
f 6/1/6 5/2/6 2/3/6 1/4/6
```

The `cube.mtl` file holds the factors. `Kd` is base colour, `Ke` is emissive, `Pr` is roughness
and `Pm` is metallic:

```mtl
# Glazed copper: warm base colour, quite smooth and very metallic.
newmtl GlazedCopper
Kd 0.82 0.36 0.22
Ke 0.02 0.01 0.005
Pr 0.28
Pm 0.85
```

> Note: the OBJ UV coordinates and normals are indexed by `v/vt/vn`. The loader flips the V
> coordinate because image rows arrive top row first. The cube's UVs are symmetrical, so this does
> not change its look.

## Step 2: Find the asset files

`load_obj_model` resolves the `.mtl` relative to the `.obj` path. The program also needs to find
the `.obj` itself from either the current directory or its own source directory:

```v
// Finds an asset in the current directory first, then beside this source file. That makes the
// tutorial work from its own folder and from the repository root.
fn asset_path(name string) string {
	if os.exists(name) {
		return name
	}
	return os.join_path(os.dir(os.abs_path(@FILE)), name)
}
```

`@FILE` is the source path of this program. `os.dir(os.abs_path(@FILE))` gives the folder that
contains `main.v` and the asset files.

## Step 3: Load the OBJ and its MTL

`neomys.load_obj_model` parses geometry and material groups. Each `usemtl` group becomes one
`ObjPart` with a material name, a diffuse texture basename, PBR factors and a `LitMesh`.

```v
	// Parse the OBJ and its MTL. load_obj_model keeps each usemtl group as a part with its mesh
	// and material factors. It does not read texture image files; the caller binds those.
	model_path := asset_path('cube.obj')
	model := neomys.load_obj_model(model_path)!
	if model.parts.len == 0 {
		return error('${model_path} has no drawable material groups')
	}
	for part in model.parts {
		println('part ${part.material}: metallic ${part.desc.metallic:.2f}, roughness ${part.desc.roughness:.2f}')
	}
```

This prints:

```text
part GlazedCopper: metallic 0.85, roughness 0.28
```

`load_obj_model` reads the `.obj` and `.mtl` **text**. It does not decode texture image files. Its
map fields are basenames such as `map_Kd`, `norm`, `map_Pr`, `map_Pm`, `map_Ao` and `map_Ke`. You
bind maps separately with texture handles.

Use `neomys.load_obj(path)` instead when you only want one merged `LitMesh` and do not need material
groups.

## Step 4: Turn on the PBR renderer

PBR mode renders the window through an HDR scene target and a tonemap. It also enables the
metallic-roughness material pipelines.

```v
	// PBR mode renders through an HDR scene target and tonemap, then draws with the
	// metallic-roughness material pipeline.
	mut window := neomys.create_window('neomys tutorial 06 - PBR', width, height)!
	mut renderer := neomys.create_renderer_with_options(window, neomys.RendererOptions{
		pbr: true
	})!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.01), 0.012, 0.02, 1.0]!
	})!
```

`pbr: true` turns on HDR and the PBR path automatically. You do not need to set `hdr` again. If
you also render to an offscreen `RenderTarget`, `draw_pbr_handle` works there too.

## Step 5: Upload PBR meshes

A `LitMesh` has positions, colours, UVs and normals. `part.pbr_mesh()` converts an OBJ part to the
compact PBR vertex layout; the shader derives normal-map tangents from UV derivatives.

```v
	// Convert each OBJ part to the PBR vertex layout and upload it once.
	mut meshes := []neomys.PbrMeshHandle{cap: model.parts.len}
	for part in model.parts {
		meshes << renderer.upload_pbr_mesh(part.pbr_mesh())!
	}
	defer {
		for mut mesh in meshes {
			renderer.destroy_pbr_mesh(mut mesh) or {}
		}
	}
```

A `PbrMeshHandle` owns its GPU vertex and index buffers. Upload it once at setup. Destroy it with
`destroy_pbr_mesh` before `renderer.destroy()`.

## Step 6: Create a base colour texture

Materials sample textures through handles. This tutorial builds a small checkerboard in memory so
it has no image file to load. A colour map is **sRGB**. Data maps such as roughness, metallic,
occlusion and normals must leave `srgb` off.

```v
// Builds a 64x64 checkerboard. The texture is sRGB because it is a base colour map. Linear data
// maps such as normals and ORM textures must leave sRGB off.
fn checker_pixels(size int) []u8 {
	mut pixels := []u8{len: size * size * 4}
	for y in 0 .. size {
		for x in 0 .. size {
			light := ((x / 8) + (y / 8)) % 2 == 0
			i := (y * size + x) * 4
			pixels[i] = if light { u8(226) } else { u8(72) }
			pixels[i + 1] = if light { u8(222) } else { u8(82) }
			pixels[i + 2] = if light { u8(214) } else { u8(96) }
			pixels[i + 3] = 255
		}
	}
	return pixels
}
```

Upload it with linear filtering, repeat wrapping and mipmaps:

```v
	// A small procedural base colour map. Materials borrow textures by handle; keep the texture
	// alive until every material that uses it is destroyed.
	mut base_texture := renderer.create_texture_with_options(texture_size, texture_size,
		checker_pixels(texture_size), neomys.TextureOptions{
			filter:  .linear
			wrap:    .repeat
			mipmaps: true
			srgb:    true
		})!
	defer {
		renderer.destroy_texture(mut base_texture) or {}
	}
	base_handle := base_texture.handle() or { return error('base colour texture has no handle') }
```

To load an image from disk instead, use `renderer.load_texture_file(path, options)` with
`neomys.TextureOptions{ filter: .linear, wrap: .repeat, mipmaps: true, srgb: true }`. It returns a
`Texture` in the same way, so `base_texture.handle()` gives you the handle to bind.

The texture must stay alive while a material references it. A material keeps usage locks and
rejects destroying a texture that it still uses.

## Step 7: Build the material

`part.desc.material_desc()` copies the factors from the MTL into a `MaterialDesc`. Then set any
maps you want to use. The material path supports these optional maps on `MaterialDesc`:

| Field | Map | Colour space |
| --- | --- | --- |
| `base_color_map` | base colour / albedo | sRGB |
| `metal_rough_map` | combined ORM: `G` roughness, `B` metallic | linear |
| `normal_map` | tangent-space normal map | linear |
| `occlusion_map` | ambient occlusion | linear |
| `emissive_map` | emission colour | sRGB |

For separate OBJ metallic and roughness images, the loader entry points
`gfx.prepare_obj_model` and `gfx.Draw.load_model` pack them into one ORM image. With the low-level
`load_obj_model` path here, create one linear ORM texture yourself or use the factors only.

```v
	// material_desc() copies the MTL factors: base colour, metallic, roughness and emissive.
	// Bind the base colour map, and leave the other maps unset so their neutral defaults apply.
	mut materials := []neomys.Material{cap: model.parts.len}
	for part in model.parts {
		mut desc := part.desc.material_desc()
		desc.base_color_map = base_handle
		materials << renderer.create_material(desc)!
	}
	defer {
		for mut material in materials {
			renderer.destroy_material(mut material) or {}
		}
	}
```

`create_material` takes the description by value and copies it. Later changes to `desc` do not
change the material. Destroy materials before the textures they use.

## Step 8: Light the scene with a key light, fill light and environment

Direct lights work the same way as in chapter 05. The PBR shader also uses the environment map for
soft fill and reflections. The environment is baked once from the view's procedural sky.

```v
	// One warm key light shapes the model. Point and spot lights use the same set_lights list.
	// No shadow map is rendered here, so the key light does not cast a shadow.
	mut key_light := neomys.directional_light([f32(-0.45), -0.8, -0.5]!,
		[f32(1.6), 1.45, 1.3]!, 1.1)
	key_light.casts_shadow = false
	cool_fill := neomys.point_light([f32(2.4), 1.8, 2.6]!, [f32(0.35), 0.55, 1.0]!,
		1.2, 9.0)
	frame_view.set_lights([key_light, cool_fill])!
	frame_view.set_ambient([f32(0.05), 0.06, 0.08]!)

	// A procedural sky gives the PBR path soft image-based fill. Bake the environment once at
	// setup, not every frame, and set the camera exposure for the HDR scene.
	frame_view.set_sky_colors([f32(0.03), 0.05, 0.12]!, [f32(0.18), 0.24, 0.36]!, [
		f32(0.03),
		0.025,
		0.03,
	]!)
	mut environment := renderer.create_environment_from_sky(frame_view,
		neomys.EnvironmentSettings{
			width:     64
			height:    32
			intensity: 0.4
		})!
	defer {
		renderer.destroy_environment(mut environment) or {}
	}
	renderer.set_environment(mut frame_view, &environment)!
	renderer.set_exposure(-0.7)
```

There are three parts:

1. `set_lights` sets the direct lights. `casts_shadow = false` keeps the default 1 × 1 shadow
   texture out of the direct light path because no shadow map exists.
2. `set_sky_colors` sets the zenith, horizon and ground colours for the sky. Then
   `create_environment_from_sky` renders that sky into a small prefiltered environment map. This is
   image-based lighting (IBL). It supplies smooth ambient light and reflections.
3. `set_exposure` sets the HDR tonemap exposure in EV100. More negative values make the image
   darker. Change it if the scene looks too bright or too dark for your display.

The sky colours and environment are only needed for the PBR fill. You can remove them and use
`set_ambient` plus lights only, but metals need an environment to reflect more than a flat colour.

## Step 9: Turn the model and draw it

The frame loop finds the measured time, moves the camera on a slow orbit, and rotates the model on
its up axis. A `Camera` value gives the projection and view matrices.

```v
		t := f32(time.since(started).seconds())
		// The camera orbits slowly, and the model turns around its up axis.
		angle := t * 0.35 + 0.6
		eye := [f32(math.cos(f64(angle)) * 3.6), 2.0, f32(math.sin(f64(angle)) * 3.6)]!
		camera := neomys.Camera{
			eye:    eye
			target: [f32(0.0), 0.0, 0.0]!
			up:     [f32(0.0), 1.0, 0.0]!
			fov_y:  f32(math.radians(46))
			near:   0.1
			far:    50.0
		}
		aspect := f32(renderer.width) / f32(renderer.height)
		vp := neomys.mat4_mul(camera.projection(aspect), camera.view())
		model_matrix := neomys.mat4_mul(neomys.mat4_rotate_y(t * 0.6),
			neomys.mat4_rotate_x(0.25))
		frame_view.set_camera_position(eye)

		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		// Each part draws with its own mesh and material.
		for i, mesh in meshes {
			renderer.draw_pbr_handle(mesh, model_matrix, vp, materials[i])!
		}
		renderer.end_view(mut frame_view)!

		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} PBR frames')
}
```

The argument order of `draw_pbr_handle` is:

```text
draw_pbr_handle(mesh, model, view_projection, material)
```

Unlike `draw_mesh`, it does not combine the model into one matrix before the call. The material is
passed by reference in the signature, and V accepts the local `Material` value from the loop. Each
material belongs to the renderer that created it.

## Step 10: Build and run

From the repository root:

```sh
v -d x11 -o /tmp/tutorial-06 shrew/neomys/tutorials/files/06-pbr/main.v
/tmp/tutorial-06          # close the window to quit
/tmp/tutorial-06 120      # render 120 frames then exit
```

From the tutorial asset folder:

```sh
cd shrew/neomys/tutorials/files/06-pbr
v -d x11 -o /tmp/tutorial-06 main.v
/tmp/tutorial-06 120
```

This chapter opens an X11 window. Compile with `-d x11` on a desktop with X11 development files.

Expected output:

```text
part GlazedCopper: metallic 0.85, roughness 0.28
rendered 120 PBR frames
```

Expected window: a dark blue background, a warm copper cube with a dark and light checker pattern
turning in front of you, and a cool fill from the right side. The surface changes brightness as it
turns because the environment and lights reflect differently at each angle.

## Try it

1. Change `Pm` to `0.0` and `Pr` to `0.6` in `cube.mtl`. The cube becomes a rough painted surface
   instead of shiny metal. Restart the program to read the new MTL.
2. Change `Kd` to `0.1 0.55 0.8` for a blue ceramic look.
3. Change `renderer.set_exposure(-0.7)` to `-1.5` or `0.0` to see the HDR tonemap range.
4. Replace the procedural checker with `renderer.load_texture_file('albedo.png', ...)` and keep
   `srgb: true`. Remember to destroy the material before the texture.
5. Add a normal map as a second texture with `srgb: false`, then set
   `desc.normal_map = normal_handle` and `desc.normal_scale = 1.0`. The PBR shader derives the
   tangent basis per pixel from the geometry UVs.
6. Add a `ShadowMap` from chapter 05 if you want the cube to cast a shadow. Remove
   `key_light.casts_shadow = false`, mark `casts_shadow = true`, and render the shadow map before the
   main view.

## Rules and gotchas

- **Colour maps use sRGB; data maps are linear.** Set `srgb: true` for base colour and emissive
  maps. Leave it off for ORM, normal, occlusion and packed masks.
- **Map fields are basenames after parsing.** `load_obj_model` does not load images. Join the map
  name with the OBJ directory before calling `load_texture_file`.
- **`material_desc()` copies factors only.** You must assign texture handles to the `MaterialDesc`
  yourself.
- **Materials borrow textures by handle.** Keep every texture alive until all materials that use
  it are destroyed. Destroy materials first.
- **PBR needs a PBR frame or a target.** `draw_pbr_handle` fails outside a frame or in a non-PBR
  window renderer. Create the window with `RendererOptions{ pbr: true }`.
- **A baked environment is not updated automatically.** If you change sky colours, bake a new
  environment.
- **`casts_shadow = false` without a shadow map.** A casting light samples the shadow map in the
  PBR path. Leave it off until you set up and render a shadow map.
- **OBJ is static.** `ObjModel` has material groups and meshes, but no skinning or animation. Use
  glTF for animated models.

The full program with comments is [`files/06-pbr/main.v`](files/06-pbr/main.v). Read
[14 — Assets and fonts](../doc/14-assets-and-fonts.md) for glTF, more OBJ/MTL details, and image
loading, and run `shrew/neomys/examples/pbr/model_viewer.v` and
`shrew/neomys-examples/pbr/ship.v` for complete viewers.

[← 05 Lighting and shadows](05-lighting-and-shadows.md) | [Tutorial index](README.md) | [07 Text and fonts →](07-text-and-fonts.md)
