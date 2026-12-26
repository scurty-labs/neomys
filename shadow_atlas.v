module neomys

import neomys.mathx
import math
import neomys.vulkan

// Neighbouring cascades overlap by this fraction of the split distance on each side. The shader
// uses the same value to blend across the overlap band.
const cascade_blend_fraction = f32(0.1)

// ShadowAtlasOptions tunes the atlas layout and depth format. The zero value keeps the classic
// layout: one full tile per slot and the renderer's window depth format.
pub struct ShadowAtlasOptions {
pub mut:
	// half_point_faces renders each point-light cube face into a quarter of a cell (half the tile
	// width and height). Six faces then need two cells instead of six. The shader reads per-slot UV
	// rects, so tiles and matrices keep their meaning.
	half_point_faces bool
	// depth_16 asks for a 16-bit depth image, which halves the atlas memory. It falls back to the
	// renderer's window depth format when the device cannot render and sample D16.
	depth_16 bool
}

// A depth atlas used by the lit and PBR paths for cascaded directional shadows and per-light
// spot/point shadows. The first `cascades` slots are directional, followed by one slot per spot light
// and six faces per point light. Each casting light reads its own slot, so several local lights can
// shadow at once. The shader receives one sampler2D and a per-slot matrix plus UV rect, so the
// existing shadow descriptor ABI stays unchanged. The grid uses up to 2 or 4 columns and only the
// rows the slots need: two slots pack as 2x1, so a sun cascade plus one spot pays for a 4 MP image
// at 2048 px tiles instead of an 8 MP one.
pub struct ShadowAtlas {
pub mut:
	size      u32 // width in pixels
	height    u32 // height in pixels
	tile_size u32
	cascades  int
	spots     int
	points    int
	// slot_px is the pixel width and height each slot renders into. Point faces are half size when
	// the atlas was created with half_point_faces.
	slot_px            [16]u32
	splits             [4]f32
	matrices           [16]Mat4
	tiles              [16][4]f32
	light_shadow_tiles [][4]f32
mut:
	depth_format        vulkan.Format
	half_point_faces    bool
	camera_forward      [4]f32
	image               vulkan.Image
	memory              vulkan.DeviceMemory
	alloc_bytes         u64
	view                vulkan.ImageView
	sampler             vulkan.Sampler
	pipeline            Pipeline
	pipeline_masked     Pipeline
	pipeline_sway       Pipeline
	descriptor          vulkan.DescriptorSet
	pool                vulkan.DescriptorPool
	instances           Buffer
	instance_capacity   int
	pending_cmd         vulkan.CommandBuffer
	fence               vulkan.Fence
	pending             bool
	initialized         bool
	resource_id         u64
	resource_generation u64
	destroyed           bool
}

// Returns the atlas's resource token for stale-handle checks.
fn (a &ShadowAtlas) token() ResourceToken {
	return ResourceToken{
		id:         a.resource_id
		generation: a.resource_generation
	}
}

// Reports whether an atlas is still live in this renderer.
fn (r &Renderer) shadow_atlas_current(a &ShadowAtlas) bool {
	return r.resources.valid(a.token(), .shadow_atlas)
}

// shadow_atlas_slots is the tile count for a layout: one per cascade and spot, six per point light.
pub fn shadow_atlas_slots(cascades int, spots int, points int) int {
	return cascades + spots + points * 6
}

// shadow_atlas_cells is the number of full cells a layout needs. A half-size point face takes a
// quarter of a cell, so four faces share one.
fn shadow_atlas_cells(cascades int, spots int, points int, half_point_faces bool) int {
	point_cells := if half_point_faces { (points * 6 + 3) / 4 } else { points * 6 }
	return cascades + spots + point_cells
}

// shadow_atlas_cells_grid picks the grid for a cell count: up to 2 or 4 columns, and only the rows
// the cells need. An empty layout takes one cell.
fn shadow_atlas_cells_grid(cells int) (int, int) {
	columns := if cells <= 1 {
		1
	} else if cells <= 4 {
		2
	} else {
		4
	}
	rows := if cells <= 0 { 1 } else { (cells + columns - 1) / columns }
	return columns, rows
}

// shadow_atlas_grid returns the tile grid a slot layout needs: up to 2 or 4 columns, and only the
// rows the slots need. Two slots pack into a 2x1 grid, so a sun cascade plus one spot pays for two
// tiles, not four. An empty layout takes one tile.
pub fn shadow_atlas_grid(cascades int, spots int, points int) (int, int) {
	return shadow_atlas_cells_grid(shadow_atlas_slots(cascades, spots, points))
}

// shadow_atlas_grid_with_options is shadow_atlas_grid for a layout with half point faces.
pub fn shadow_atlas_grid_with_options(cascades int, spots int, points int,
	options ShadowAtlasOptions) (int, int) {
	return shadow_atlas_cells_grid(shadow_atlas_cells(cascades, spots, points,
		options.half_point_faces))
}

// shadow_depth_format_supported reports whether a depth format can be both rendered and sampled
// through optimal tiling, which the atlas needs.
fn shadow_depth_format_supported(device &GpuDevice, format vulkan.Format) bool {
	mut properties := vulkan.FormatProperties{}
	vulkan.get_physical_device_format_properties(device.physical, format, &properties)
	return properties.optimal_tiling_features & vulkan.format_feature_depth_stencil_attachment_bit != 0
		&& properties.optimal_tiling_features & vulkan.format_feature_sampled_image_bit != 0
}

// depth_format_name is the exact depth format the device accepted, for reports and tests.
pub fn (a &ShadowAtlas) depth_format_name() string {
	return match a.depth_format {
		.d16_unorm { 'D16' }
		.d16_unorm_s8_uint { 'D16S8' }
		.d24_unorm_s8_uint { 'D24S8' }
		.d32_sfloat { 'D32' }
		else { 'depth' }
	}
}

// bytes_per_texel is the shadow image memory per texel for the chosen depth format.
pub fn (a &ShadowAtlas) bytes_per_texel() u32 {
	return match a.depth_format {
		.d16_unorm { 2 }
		.d16_unorm_s8_uint { 3 }
		else { 4 }
	}
}

// memory_bytes is the atlas depth image size in bytes, before driver allocation padding.
pub fn (a &ShadowAtlas) memory_bytes() u64 {
	return u64(a.size) * u64(a.height) * u64(a.bytes_per_texel())
}

// allocation_bytes is the size the driver reserved for the image (vkGetImageMemoryRequirements).
pub fn (a &ShadowAtlas) allocation_bytes() u64 {
	return a.alloc_bytes
}

// Creates an atlas whose grid fits the used slots with as few tiles as possible: up to 2 or 4
// columns, and only the rows the slots need. Two slots pack into a 2x1 atlas, so a sun cascade plus
// one spot pays for two tiles, not four. A cascade count of 4 needs slots 0..3; each spot light
// consumes one slot and each point light six. The total must fit in the sixteen slots. This is the
// classic layout; create_shadow_atlas_with_options can halve point faces or use a 16-bit image.
pub fn (mut r Renderer) create_shadow_atlas(tile_size u32, cascades int, spots int,
	points int) !ShadowAtlas {
	return r.create_shadow_atlas_with_options(tile_size, cascades, spots, points,
		ShadowAtlasOptions{})
}

// create_shadow_atlas_with_options is create_shadow_atlas with a layout and depth format choice.
pub fn (mut r Renderer) create_shadow_atlas_with_options(tile_size u32, cascades int, spots int,
	points int, options ShadowAtlasOptions) !ShadowAtlas {
	if r.destroyed {
		return error('create_shadow_atlas called after destroy')
	}
	if tile_size == 0 || tile_size > 2048 {
		return error('shadow atlas tile size must be between 1 and 2048')
	}
	if cascades < 0 || cascades > 4 {
		return error('shadow atlas supports 0..4 cascades')
	}
	if spots < 0 || spots > 4 {
		return error('shadow atlas supports 0..4 spot shadows')
	}
	if points < 0 || points > 2 {
		return error('shadow atlas supports 0..2 point shadows')
	}
	if shadow_atlas_slots(cascades, spots, points) > 16 {
		return error('shadow atlas slots overflow: ${cascades} cascades, ${spots} spots, ${points} point lights')
	}
	if options.half_point_faces && tile_size % 2 != 0 {
		return error('half point faces need an even tile size')
	}
	columns, rows := shadow_atlas_grid_with_options(cascades, spots, points, options)
	mut atlas := ShadowAtlas{
		tile_size:        tile_size
		size:             tile_size * u32(columns)
		height:           tile_size * u32(rows)
		cascades:         cascades
		spots:            spots
		points:           points
		half_point_faces: options.half_point_faces
		depth_format:     r.depth_format
	}
	if options.depth_16 && shadow_depth_format_supported(r.device, .d16_unorm) {
		atlas.depth_format = .d16_unorm
	}
	step_x := 1.0 / f32(columns)
	step_y := 1.0 / f32(rows)
	for i in 0 .. 16 {
		x := f32(i % columns) * step_x
		y := f32(i / columns) * step_y
		atlas.tiles[i] = [x, y, step_x, step_y]!
		atlas.slot_px[i] = tile_size
	}
	if options.half_point_faces {
		half_px := tile_size / 2
		point_start := cascades + spots
		for face in 0 .. points * 6 {
			slot := point_start + face
			cell := point_start + face / 4
			sub := face % 4
			cell_x := f32(cell % columns) * step_x
			cell_y := f32(cell / columns) * step_y
			sub_x := f32(sub % 2) * 0.5
			sub_y := f32(sub / 2) * 0.5
			atlas.tiles[slot] = [cell_x + sub_x * step_x, cell_y + sub_y * step_y, step_x * 0.5,
				step_y * 0.5]!
			atlas.slot_px[slot] = half_px
		}
	}
	mut ok := false
	defer {
		if !ok {
			atlas.destroy(r.device, r.descriptor_pool)
		}
	}
	image_ci := vulkan.ImageCreateInfo{
		s_type:         .image_create_info
		image_type:     .n2_d
		format:         atlas.depth_format
		extent:         vulkan.Extent3D{
			width:  atlas.size
			height: atlas.height
			depth:  1
		}
		mip_levels:     1
		array_layers:   1
		samples:        vulkan.sample_count_1_bit
		tiling:         .optimal
		usage:          vulkan.image_usage_depth_stencil_attachment_bit |
			vulkan.image_usage_sampled_bit
		sharing_mode:   .exclusive
		initial_layout: .undefined
	}
	if vulkan.create_image(r.device.handle, &image_ci, unsafe { nil }, &atlas.image) != .success {
		return error('vkCreateImage (shadow atlas) failed')
	}
	mut requirements := vulkan.MemoryRequirements{}
	vulkan.get_image_memory_requirements(r.device.handle, atlas.image, &requirements)
	atlas.alloc_bytes = requirements.size
	memory_type := r.device.find_memory_type(requirements.memory_type_bits,
		vulkan.memory_property_device_local_bit)!
	atlas.memory = r.device.allocate_image_memory(requirements, memory_type, atlas.image)!
	view_ci := vulkan.ImageViewCreateInfo{
		s_type:            .image_view_create_info
		image:             atlas.image
		view_type:         .n2_d
		format:            atlas.depth_format
		subresource_range: vulkan.ImageSubresourceRange{
			aspect_mask: vulkan.image_aspect_depth_bit
			level_count: 1
			layer_count: 1
		}
	}
	if vulkan.create_image_view(r.device.handle, &view_ci, unsafe { nil }, &atlas.view) != .success {
		return error('vkCreateImageView (shadow atlas) failed')
	}
	atlas.sampler = create_shadow_sampler(r.device)!
	descriptor := create_texture_descriptor(r.device, r.descriptor_layout, atlas.sampler, atlas.view)!
	atlas.descriptor = descriptor.set
	atlas.pool = descriptor.pool
	atlas.pipeline = create_shadow_pipeline(r.device, atlas.depth_format, false)!
	atlas.pipeline_masked = create_masked_shadow_pipeline(r.device, atlas.depth_format,
		r.descriptor_layout)!
	atlas.pipeline_sway = create_sway_shadow_pipeline(r.device, atlas.depth_format,
		r.descriptor_layout)!
	atlas.instances = r.create_host_buffer(u64(max_instances) * u64(sizeof(Instance)),
		vulkan.buffer_usage_vertex_buffer_bit)!
	atlas.instance_capacity = max_instances
	atlas.fence = r.device.create_fence(true, 'shadow atlas')!
	token := r.resources.register(.shadow_atlas)
	atlas.resource_id = token.id
	atlas.resource_generation = token.generation
	ok = true
	return atlas
}

// Grows the shadow atlas host instance buffer when a render needs more instances than it holds.
fn (mut r Renderer) ensure_shadow_atlas_instances(mut atlas ShadowAtlas, needed int) ! {
	if needed <= atlas.instance_capacity {
		return
	}
	next := grow_capacity(atlas.instance_capacity, needed)
	mut replacement := r.create_host_buffer(u64(next) * u64(sizeof(Instance)),
		vulkan.buffer_usage_vertex_buffer_bit)!
	mut old := atlas.instances
	r.defer_buffer(mut old)
	atlas.instances = replacement
	atlas.instance_capacity = next
}

// Waits for a previously submitted atlas update and recycles its command buffer. The wait usually
// returns at once because the update overlaps presentation.
fn (mut r Renderer) reap_shadow_atlas_update(mut atlas ShadowAtlas) ! {
	if !atlas.pending {
		return
	}
	r.device.wait_for_fence(atlas.fence, 'shadow atlas update')!
	r.device.reset_fence(atlas.fence)
	vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &atlas.pending_cmd)
	atlas.pending_cmd = vulkan.CommandBuffer(0)
	atlas.pending = false
}

// Transforms a 3D point by a matrix and returns the xyz result. Cascade fitting uses it to project
// slice corners into light space.
fn mat4_point(m Mat4, p [3]f32) [3]f32 {
	return [
		m[0][0] * p[0] + m[0][1] * p[1] + m[0][2] * p[2] + m[0][3],
		m[1][0] * p[0] + m[1][1] * p[1] + m[1][2] * p[2] + m[1][3],
		m[2][0] * p[0] + m[2][1] * p[1] + m[2][2] * p[2] + m[2][3],
	]!
}

// Computes up to four practical cascade split distances between the camera's near and far planes.
fn cascade_split_distances(camera Camera, count int) [4]f32 {
	mut splits := [f32(0), 0, 0, 0]!
	lambda := f32(0.75)
	for i in 1 .. count + 1 {
		t := f32(i) / f32(count)
		split := camera.near + (camera.far - camera.near) *
			(lambda * t + (1.0 - lambda) * t * t)
		splits[i - 1] = split
	}
	return splits
}

// Returns the eight corners of a camera frustum slice between near and far. Cascade fitting uses them
// to bound the light projection.
fn camera_slice_corners(camera Camera, aspect f32, near f32, far f32) [][3]f32 {
	forward := mathx.vec3_normalize(mathx.vec3_sub(camera.target, camera.eye))
	mut up := mathx.vec3_normalize(camera.up)
	right := mathx.vec3_normalize(mathx.vec3_cross(forward, up))
	up = mathx.vec3_normalize(mathx.vec3_cross(right, forward))
	tan_half := f32(math.tan(f64(camera.fov_y) * 0.5))
	mut corners := [][3]f32{cap: 8}
	for distance in [near, far] {
		half_height := tan_half * distance
		half_width := half_height * aspect
		center := [
			camera.eye[0] + forward[0] * distance,
			camera.eye[1] + forward[1] * distance,
			camera.eye[2] + forward[2] * distance,
		]!
		for sx in [f32(-1), 1] {
			for sy in [f32(-1), 1] {
				corners << [
					center[0] + right[0] * half_width * sx + up[0] * half_height * sy,
					center[1] + right[1] * half_width * sx + up[1] * half_height * sy,
					center[2] + right[2] * half_width * sx + up[2] * half_height * sy,
				]!
			}
		}
	}
	return corners
}

// Picks a stable up vector for a shadow camera. A direction near the poles uses +Z so the look-at
// basis does not collapse.
fn shadow_up(direction [3]f32) [3]f32 {
	return if math.abs(direction[1]) > 0.99 { [f32(0), 0, 1]! } else { [f32(0), 1, 0]! }
}

// Builds the view matrix shared by the local-light tiles. The light looks one unit along its
// direction, so only the orientation matters.
fn light_shadow_view(position [3]f32, direction [3]f32) Mat4 {
	target := [
		position[0] + direction[0],
		position[1] + direction[1],
		position[2] + direction[2],
	]!
	return mat4_look_at(position, target, shadow_up(direction))
}

// Builds a texel-snapped light-space matrix that covers one camera slice. Snapping and padding reduce
// shadow shimmer and keep the PCF kernel inside the tile.
fn fit_cascade(camera Camera, aspect f32, direction [3]f32, near f32, far f32,
	tile_size u32) Mat4 {
	corners := camera_slice_corners(camera, aspect, near, far)
	mut center := [f32(0), 0, 0]!
	for corner in corners {
		center[0] += corner[0] / f32(corners.len)
		center[1] += corner[1] / f32(corners.len)
		center[2] += corner[2] / f32(corners.len)
	}
	mut radius := f32(0)
	for corner in corners {
		d := mathx.vec3_dot(mathx.vec3_sub(corner, center), mathx.vec3_sub(corner, center))
		if d > radius {
			radius = d
		}
	}
	radius = f32(math.sqrt(f64(radius))) + 0.05
	light_dir := mathx.vec3_normalize(direction)
	up := shadow_up(light_dir)
	eye := [
		center[0] - light_dir[0] * (radius + 2.0),
		center[1] - light_dir[1] * (radius + 2.0),
		center[2] - light_dir[2] * (radius + 2.0),
	]!
	view := mat4_look_at(eye, center, up)
	mut min_x := f32(1e30)
	mut max_x := f32(-1e30)
	mut min_y := f32(1e30)
	mut max_y := f32(-1e30)
	mut min_z := f32(1e30)
	for corner in corners {
		p := mat4_point(view, corner)
		if p[0] < min_x {
			min_x = p[0]
		}
		if p[0] > max_x {
			max_x = p[0]
		}
		if p[1] < min_y {
			min_y = p[1]
		}
		if p[1] > max_y {
			max_y = p[1]
		}
		if p[2] < min_z {
			min_z = p[2]
		}
	}
	// Start the light-space depth range at the light, not at the cascade slice. Casters between
	// the light and the slice still have to write depth, especially while neighbouring cascades
	// are blended across their overlap band.
	near_z := f32(0.01)
	far_z := f32(math.max(f64(-min_z), f64(near_z) + 0.01))
	// Fit a square, texel-snapped area around the light-space bounds. Snapping the centre to whole
	// shadow texels keeps edge shimmer down as the camera moves, and the extra texel is padding for
	// the 3x3 PCF kernel.
	mut extent := f32(math.max(f64(max_x - min_x), f64(max_y - min_y)))
	if extent < 0.001 {
		extent = 0.001
	}
	texel := extent / f32(tile_size)
	center_x := f32(math.round(f64((min_x + max_x) * 0.5 / texel))) * texel
	center_y := f32(math.round(f64((min_y + max_y) * 0.5 / texel))) * texel
	half := extent * 0.5 + texel
	projection := mat4_ortho(center_x - half, center_x + half, center_y - half,
		center_y + half, near_z, far_z)
	return mat4_mul(projection, view)
}

// Builds the view-projection matrix for a spot light's shadow tile. The tile covers the whole cone;
// a projection at exactly 180 degrees is degenerate, so the field of view stops just below it.
fn spot_shadow_matrix(light Light) Mat4 {
	direction := mathx.vec3_normalize(light.direction)
	fov := f32(math.min(f64(light.outer_degrees * 2.0 * 0.017453292519943295), math.pi - 0.01))
	projection := mat4_perspective(fov, 1.0, 0.05, f32(math.max(f64(light.range), 0.1)))
	return mat4_mul(projection, light_shadow_view(light.position, direction))
}

const point_shadow_directions = [
	[f32(1), 0, 0]!,
	[f32(-1), 0, 0]!,
	[f32(0), 1, 0]!,
	[f32(0), -1, 0]!,
	[f32(0), 0, 1]!,
	[f32(0), 0, -1]!,
]

// Builds one cube-face view-projection matrix for a point light's shadow tile.
fn point_shadow_matrix(light Light, face int) Mat4 {
	direction := point_shadow_directions[face]
	projection := mat4_perspective(f32(math.pi * 0.5), 1.0, 0.05,
		f32(math.max(f64(light.range), 0.1)))
	return mat4_mul(projection, light_shadow_view(light.position, direction))
}

// Copies the atlas's matrices, tiles and camera basis into the view's scene block and makes the atlas
// its shadow source.
fn (mut r Renderer) use_shadow_atlas_internal(mut view View, atlas &ShadowAtlas) {
	view.shadow_source = atlas.token()
	view.shadow_kind = .shadow_atlas
	view.shadow_descriptor = atlas.descriptor
	view.scene.shadow_matrices = atlas.matrices
	view.scene.shadow_tiles = atlas.tiles
	view.scene.cascade_splits = atlas.splits
	view.light_shadows = atlas.light_shadow_tiles.clone()
	view.scene.camera_forward = atlas.camera_forward
	view.scene.shadow_params[3] = f32(atlas.cascades)
}

// Makes a rendered atlas this view's shadow source for subsequent lit and PBR draws. The atlas data
// is uploaded to every in-flight scene descriptor by write_scene when a frame is open, and the
// binding persists on this view across frames. Without an atlas the lit shader falls back to the
// single shadow map, so only its first directional light is shadowed.
pub fn (mut r Renderer) use_shadow_atlas(mut view View, atlas &ShadowAtlas) ! {
	if atlas.destroyed {
		return error('use_shadow_atlas: shadow atlas was destroyed')
	}
	if !r.shadow_atlas_current(atlas) {
		return error('use_shadow_atlas: shadow atlas handle is stale')
	}
	if !atlas.initialized {
		return error('use_shadow_atlas: render the atlas before activating it')
	}
	r.use_shadow_atlas_internal(mut view, atlas)
}

// Returns an all-zero per-light tile table with one entry per light. The renderer sizes it to the
// current light list, so a light list that shrinks cannot keep an old tile from an earlier frame.
fn empty_light_shadow_tiles(count int) [][4]f32 {
	return [][4]f32{len: count}
}

// Renders the requested cascades, spot shadows and point-shadow faces from the current light list and
// the supplied casters. The first directional light with casts_shadow supplies the cascades. Every
// casts_shadow spot light consumes one slot; every casts_shadow point light consumes six. A casting
// directional light needs at least one cascade slot.
pub fn (mut r Renderer) render_shadow_atlas(mut view View, mut atlas ShadowAtlas, camera Camera,
	aspect f32, casters []ShadowCaster) ! {
	r.reap_shadow_atlas_update(mut atlas)!
	if atlas.destroyed {
		return error('render_shadow_atlas: shadow atlas was destroyed')
	}
	if !r.shadow_atlas_current(atlas) {
		return error('render_shadow_atlas: shadow atlas handle is stale')
	}
	if !math.is_finite(f64(aspect)) || aspect <= 0 {
		return error('render_shadow_atlas needs a positive finite aspect ratio')
	}
	mut total := 0
	for caster in casters {
		// A sway caster's lit-format mesh is unused; its own mesh is checked by the validator.
		if !caster.has_sway() {
			if caster.mesh.destroyed {
				return error('render_shadow_atlas: mesh handle was destroyed')
			}
			if !r.lit_mesh_current(&caster.mesh) {
				return error('render_shadow_atlas: mesh handle is stale')
			}
		}
		r.validate_masked_shadow_caster(caster) or {
			return error('render_shadow_atlas: ${err}')
		}
		total += caster.instances.len
	}
	if total == 0 {
		return error('render_shadow_atlas needs at least one instance')
	}
	r.ensure_shadow_atlas_instances(mut atlas, total)!

	view.scene.camera_position = [camera.eye[0], camera.eye[1], camera.eye[2], 1.0]!
	mut directional_index := -1
	for i, light in view.lights {
		if light.kind == .directional && light.casts_shadow {
			directional_index = i
			break
		}
	}
	mut used_tiles := []int{cap: 16}
	if atlas.cascades > 0 {
		if directional_index < 0 {
			return error('render_shadow_atlas needs a directional light with casts_shadow for cascades')
		}
		atlas.splits = cascade_split_distances(camera, atlas.cascades)
		forward := mathx.vec3_normalize(mathx.vec3_sub(camera.target, camera.eye))
		atlas.camera_forward = [forward[0], forward[1], forward[2], 0]!
		for cascade in 0 .. atlas.cascades {
			// Overlap each split by the same 10% band the shader blends over. Both maps therefore
			// contain valid depth throughout the transition, including receiver and caster geometry.
			near := if cascade == 0 {
				camera.near
			} else {
				atlas.splits[cascade - 1] * (1.0 - cascade_blend_fraction)
			}
			far := if cascade == atlas.cascades - 1 {
				camera.far
			} else {
				atlas.splits[cascade] * (1.0 + cascade_blend_fraction)
			}
			atlas.matrices[cascade] = fit_cascade(camera, aspect,
				view.lights[directional_index].direction, near, far, atlas.tile_size)
			used_tiles << cascade
		}
	} else if directional_index >= 0 {
		return error('render_shadow_atlas needs at least one cascade for a shadow-casting directional light')
	}
	atlas.light_shadow_tiles = empty_light_shadow_tiles(view.lights.len)
	mut spot_count := 0
	mut point_count := 0
	for i, light in view.lights {
		if !light.casts_shadow || light.kind == .directional {
			continue
		}
		if light.kind == .spot {
			if spot_count >= atlas.spots {
				return error('render_shadow_atlas: more casting spot lights than reserved slots')
			}
			start := atlas.cascades + spot_count
			atlas.matrices[start] = spot_shadow_matrix(light)
			atlas.light_shadow_tiles[i] = [f32(start), 1, 1, 0]!
			used_tiles << start
			spot_count++
		} else {
			if point_count >= atlas.points {
				return error('render_shadow_atlas: more casting point lights than reserved slots')
			}
			start := atlas.cascades + atlas.spots + point_count * 6
			for face in 0 .. 6 {
				atlas.matrices[start + face] = point_shadow_matrix(light, face)
				used_tiles << start + face
			}
			atlas.light_shadow_tiles[i] = [f32(start), 6, 1, 0]!
			point_count++
		}
	}
	unsafe {
		mut dst := &Instance(atlas.instances.mapped)
		mut slot := 0
		for caster in casters {
			for instance in caster.instances {
				dst[slot] = instance
				slot++
			}
		}
	}
	allocate := vulkan.CommandBufferAllocateInfo{
		s_type:               .command_buffer_allocate_info
		command_pool:         r.command_pool
		level:                .primary
		command_buffer_count: 1
	}
	mut cmd := vulkan.CommandBuffer(0)
	if vulkan.allocate_command_buffers(r.device.handle, &allocate, &cmd) != .success {
		return error('vkAllocateCommandBuffers (shadow atlas) failed')
	}
	begin := vulkan.CommandBufferBeginInfo{
		s_type: .command_buffer_begin_info
		flags:  vulkan.command_buffer_usage_one_time_submit_bit
	}
	if vulkan.begin_command_buffer(cmd, &begin) != .success {
		vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &cmd)
		return error('vkBeginCommandBuffer (shadow atlas) failed')
	}
	// One scope clears every slot the shader can read; unused slots are never sampled. Each tile is
	// then drawn through its own viewport and scissor inside that scope.
	transition_for_depth_attachment(cmd, atlas.image)
	classic_depth_pass := !r.device.dynamic_rendering && r.device.classic != unsafe { nil }
	if classic_depth_pass {
		mut classic := unsafe { r.device.classic }
		classic.begin_classic_depth_pass(cmd, atlas.view, atlas.depth_format,
			vulkan.sample_count_1_bit, vulkan.Extent2D{
				width:  atlas.size
				height: atlas.height
			}, 1.0)!
	} else {
		cmd_begin_depth_rendering(cmd, atlas.view, vulkan.Extent2D{
			width:  atlas.size
			height: atlas.height
		}, 1.0)
	}
	mut instance_buffer := atlas.instances.handle
	instance_offset := u64(0)
	vulkan.cmd_bind_vertex_buffers(cmd, 1, 1, &instance_buffer, &instance_offset)
	for tile_index in used_tiles {
		tile_x := int(atlas.tiles[tile_index][0] * f32(atlas.size))
		tile_y := int(atlas.tiles[tile_index][1] * f32(atlas.height))
		px := if atlas.slot_px[tile_index] > 0 {
			atlas.slot_px[tile_index]
		} else {
			atlas.tile_size
		}
		viewport := vulkan.Viewport{
			x:         f32(tile_x)
			y:         f32(tile_y)
			width:     f32(px)
			height:    f32(px)
			min_depth: 0.0
			max_depth: 1.0
		}
		scissor := vulkan.Rect2D{
			offset: vulkan.Offset2D{
				x: tile_x
				y: tile_y
			}
			extent: vulkan.Extent2D{
				width:  px
				height: px
			}
		}
		vulkan.cmd_set_viewport(cmd, 0, 1, &viewport)
		vulkan.cmd_set_scissor(cmd, 0, 1, &scissor)
		record_shadow_casters(cmd, &atlas.pipeline, &atlas.pipeline_masked, &atlas.pipeline_sway,
			atlas.matrices[tile_index], casters)
	}
	if classic_depth_pass {
		vulkan.cmd_end_render_pass(cmd)
	} else {
		cmd_end_dynamic_rendering(cmd)
	}
	// The atlas is sampled by the next queue submission, so the barrier both restores the sampleable
	// layout and makes the depth writes visible to fragment shaders across the submission boundary.
	transition_from_depth_attachment(cmd, atlas.image)
	if vulkan.end_command_buffer(cmd) != .success {
		vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &cmd)
		return error('vkEndCommandBuffer (shadow atlas) failed')
	}
	r.device.reset_fence(atlas.fence)
	r.device.submit(cmd, atlas.fence, 'shadow atlas') or {
		vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &cmd)
		return err
	}
	atlas.pending_cmd = cmd
	atlas.pending = true
	atlas.initialized = true
	r.use_shadow_atlas_internal(mut view, atlas)
}

// Clears the cascade-specific scene fields when returning to a plain single shadow map.
fn (mut r Renderer) reset_shadow_atlas_state(mut view View) {
	view.scene.shadow_params[3] = 0
	view.light_shadows = empty_light_shadow_tiles(view.lights.len)
}

// Waits for any pending atlas update and destroys its Vulkan objects. Views that named the atlas keep
// its token, so sampling one falls back to the renderer's default 1x1 white shadow source.
pub fn (mut r Renderer) destroy_shadow_atlas(mut atlas ShadowAtlas) ! {
	r.reap_shadow_atlas_update(mut atlas) or {}
	if r.destroyed || atlas.destroyed {
		return
	}
	r.check_not_recording('destroy_shadow_atlas')!
	if !r.shadow_atlas_current(atlas) {
		return error('destroy_shadow_atlas: shadow atlas handle is stale')
	}
	r.device.wait_idle()!
	r.device.clear_classic_framebuffers()
	if atlas.pending_cmd != vulkan.CommandBuffer(0) {
		vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &atlas.pending_cmd)
		atlas.pending_cmd = vulkan.CommandBuffer(0)
		atlas.pending = false
	}
	atlas.pipeline.destroy(r.device)
	atlas.pipeline_masked.destroy(r.device)
	atlas.pipeline_sway.destroy(r.device)
	if atlas.pool != vulkan.DescriptorPool(0) {
		vulkan.destroy_descriptor_pool(r.device.handle, atlas.pool, unsafe { nil })
		atlas.pool = vulkan.DescriptorPool(0)
	}
	atlas.descriptor = vulkan.DescriptorSet(0)
	if atlas.sampler != vulkan.Sampler(0) {
		vulkan.destroy_sampler(r.device.handle, atlas.sampler, unsafe { nil })
	}
	r.defer_buffer(mut atlas.instances)
	if atlas.fence != vulkan.Fence(0) {
		r.device.destroy_fence(atlas.fence)
	}
	if atlas.view != vulkan.ImageView(0) {
		vulkan.destroy_image_view(r.device.handle, atlas.view, unsafe { nil })
	}
	if atlas.image != vulkan.Image(0) {
		vulkan.destroy_image(r.device.handle, atlas.image, unsafe { nil })
	}
	if atlas.memory != vulkan.DeviceMemory(0) {
		r.device.free_memory(atlas.memory)
	}
	r.resources.release(atlas.token(), .shadow_atlas)
	atlas.destroyed = true
}

// Releases the atlas's objects during creation failure or renderer teardown. It does not wait for a
// submitted update.
fn (mut atlas ShadowAtlas) destroy(device &GpuDevice, descriptor_pool vulkan.DescriptorPool) {
	_ = descriptor_pool
	atlas.pipeline.destroy(device)
	atlas.pipeline_masked.destroy(device)
	atlas.pipeline_sway.destroy(device)
	if atlas.fence != vulkan.Fence(0) {
		device.destroy_fence(atlas.fence)
	}
	if atlas.pool != vulkan.DescriptorPool(0) {
		vulkan.destroy_descriptor_pool(device.handle, atlas.pool, unsafe { nil })
		atlas.pool = vulkan.DescriptorPool(0)
	}
	atlas.descriptor = vulkan.DescriptorSet(0)
	if atlas.sampler != vulkan.Sampler(0) {
		vulkan.destroy_sampler(device.handle, atlas.sampler, unsafe { nil })
	}
	atlas.instances.destroy(device)
	if atlas.view != vulkan.ImageView(0) {
		vulkan.destroy_image_view(device.handle, atlas.view, unsafe { nil })
	}
	if atlas.image != vulkan.Image(0) {
		vulkan.destroy_image(device.handle, atlas.image, unsafe { nil })
	}
	if atlas.memory != vulkan.DeviceMemory(0) {
		device.free_memory(atlas.memory)
	}
}
