module neomys

import os
import sync
import time
import neomys.vulkan

// The main renderer descriptor pool holds internal scene, window and transient bake sets. Textures,
// materials, compute buffers and jobs, cull systems and environments own descriptor pools, so live
// developer resources grow without a fixed ceiling. The capacity here is the pool's starting size and
// the initial reported budget for growth diagnostics.
const descriptor_set_capacity = 1024
const initial_material_capacity = 256

// elapsed_ms converts the time since a startup phase began into milliseconds. StartupStats uses it to
// report where renderer creation spends its time.
fn elapsed_ms(started time.Time) f32 {
	return f32(time.since(started).microseconds()) / 1000.0
}

// StartupStats reports where renderer creation spent its time. It is measured once at creation and
// kept for diagnostics; pipeline_cache_loaded_bytes is the data read from the on-disk cache (0 on a
// cold start or when the driver returned no cache).
pub struct StartupStats {
pub mut:
	device_name                 string
	instance_ms                 f32
	device_ms                   f32
	swapchain_ms                f32
	pipelines_ms                f32
	resources_ms                f32
	total_ms                    f32
	pipeline_cache_path         string
	pipeline_cache_loaded_bytes u64
}

// PassTiming is one named GPU phase measured by a begin/end timestamp pair. Names come from the
// renderer's fixed phases (`scene`, `ssao`, `overlay`, `post`). GPU times are read after the frame's
// fence signals, so pass_timings() describes the last completed frame.
pub struct PassTiming {
pub:
	name   string
	gpu_ms f32
}

// Per-frame work counters, reset by begin_view. uploaded_bytes counts geometry
// copied into the frame's host-visible buffers; cached MeshHandle draws upload nothing.
pub struct FrameStats {
pub mut:
	draw_calls     int
	instance_count int
	index_count    int
	vertex_count   int
	uploaded_bytes int
	pipeline_binds int
	// Real 2D work for the frame. batch_* cover the 2D batch; sprite_* cover instanced sprite
	// draws. texture_binds counts the descriptor binds issued by those two paths.
	batch_quads    int
	batch_vertices int
	batch_draws    int
	batch_flushes  int
	texture_binds  int
	sprite_draws   int
	sprite_quads   int
	// PBR sub-timings are CPU command recording and are collected only while NEOMYS_PBR_PROFILE is
	// set. Frame phase timings are always collected for target readbacks: record and the CPU copies
	// are CPU work; submit/wait timings include CPU submission plus GPU completion.
	pbr_material_bind_ns    u64
	pbr_draw_record_ns      u64
	record_ns               u64
	render_submit_wait_ns   u64
	readback_submit_wait_ns u64
	readback_cpu_ns         u64
	tonemap_cpu_ns          u64
}

// Renderer is the public rendering facade. It owns pipelines, caches, buffers and the per-frame
// draw lists, and records each view through the active Device. 3D draws are depth-tested, back-face
// culled and opaque; 2D draws sample the active texture, ignore the depth buffer and are always
// recorded after the 3D draws, so they behave as an overlay.
@[heap]
pub struct Renderer {
pub mut:
	width  u32
	height u32
	// lost becomes true after the driver reports VK_ERROR_DEVICE_LOST. Further frame recording is
	// rejected; destroy() still releases the handles the application owns.
	lost bool
mut:
	options           RendererOptions
	memory_policy     MemoryPolicy
	startup           StartupStats
	last_pass_timings []PassTiming
	// owner_thread is the id of the thread that created the renderer. Neomys is single-threaded:
	// every mutating call must come from this thread. It is 0 only for the zero value.
	owner_thread   u64
	exposure_ev100 f32
	// Post chain applied by the window resolve pass; see postfx.v.
	postfx PostFxSettings
	// low_shading selects the cheap PBR response for standard materials; see RendererOptions.
	low_shading bool
	// Optional presentation rectangle inside the swapchain, in pixels. Zero width or height means
	// the full swapchain. The HDR resolve writes the scene only inside this rectangle and the rest
	// of the swapchain is cleared black, so a mobile build can present a centered window.
	content_rect_x u32
	content_rect_y u32
	content_rect_w u32
	content_rect_h u32
	// Custom resolve shaders; zero uses the embedded tonemap shader.
	postfx_shader PostFxShader
	caps          Caps
	device        GpuDevice
	// A renderer created on a public Device borrows its Vulkan device, one of its surfaces, that
	// surface's swapchain and its Device-owned frame slots. It owns its caches, but not the device,
	// instance, surface, swapchain or frame command pool; those stay alive until Device.destroy and
	// the renderer reference count drops to zero. The renderer is a heap object so the Surface can
	// keep a stable pointer to it.
	device_ref  ?&Device
	surface_ref ?&Surface
	// swapchain points into the Surface-owned swapchain, so a resize replaces the contents without
	// moving the pointer the renderer uses. A headless renderer leaves it nil.
	swapchain &Swapchain = unsafe { nil }
	// owns_device is true when this renderer created its own Device (the create_renderer* and
	// create_headless_renderer* functions). destroy() then releases the Device after the renderer's
	// resources, instead of borrowing a caller-owned Device.
	owns_device      bool
	surface_provider ?SurfaceProvider
	surface          vulkan.SurfaceKHR
	ssao_window      WindowSsao
	window_scene     WindowScene
	// Legacy and direct-LDR window pass attachments (MSAA colour and depth). HDR window mode uses
	// window_scene instead.
	window_attachments WindowAttachments
	depth_format       vulkan.Format
	pipeline_cache     PipelineCache
	// Pipelines built for the window world pass: the HDR scene pass or the direct-LDR swapchain
	// pass. Empty in legacy mode, which uses pipeline_cache above for the swapchain pass.
	world_pipeline_cache            PipelineCache
	sky_pipeline                    Pipeline
	pipelines_ready                 bool
	sky_pending                     bool
	descriptor_layout               vulkan.DescriptorSetLayout
	scene_layout                    vulkan.DescriptorSetLayout
	compute_layout                  vulkan.DescriptorSetLayout
	cull_layout                     vulkan.DescriptorSetLayout
	descriptor_pool                 vulkan.DescriptorPool
	white                           Texture
	default_shadow                  Texture
	light_view_projection           Mat4
	active_descriptor               vulkan.DescriptorSet
	command_pool                    vulkan.CommandPool
	staging                         StagingRing
	allocator                       voidptr
	resources                       ResourceRegistry
	texture_uses                    map[u64]int
	shader_uses                     map[u64]int
	material_shader_modules         map[u64]vulkan.ShaderModule
	pbr_material_layout             vulkan.DescriptorSetLayout
	environment_layout              vulkan.DescriptorSetLayout
	gi_layout                       vulkan.DescriptorSetLayout
	default_environment_prefiltered Texture
	default_environment_brdf        Texture
	default_environment_descriptor  vulkan.DescriptorSet
	default_gi_params               Buffer
	default_gi_probe_maps           Buffer
	default_gi_probe_meta           Buffer
	default_gi_descriptor           vulkan.DescriptorSet
	environments                    map[u64]EnvironmentResource
	environment_next_id             u64
	// Probe-based global illumination volumes (gi.v), keyed by GiVolume.id.
	gi_volumes                map[u64]GiVolumeResource
	gi_volume_next_id         u64
	material_count            int
	texture_count             int
	pbr_flat_normal           Texture
	pbr_black                 Texture
	pbr_neutral_orm           Texture
	pbr_draws                 []PbrDraw
	pbr_masked_draws          []PbrDraw
	pbr_blend_draws           []PbrDraw
	pbr_instanced_draws       []PbrInstancedDraw
	pbr_instanced_blend_draws []PbrInstancedDraw
	pbr_pass                  PassIdentity
	pbr_target                PipelineTarget
	pbr_samples               u32
	// pbr_fast_light matches the scene most recently written by write_scene: the view has one
	// shadowless directional light, so standard PBR draws use the lean fragment shader variant.
	pbr_fast_light bool
	// Every PBR pipeline, including the standard opaque/masked variants, keyed by shader id. This map
	// is the active entry of pbr_pipeline_sets, not a separate cache.
	pbr_pipelines map[u64]PbrShaderPipelines
	// Pipelines cached per pass identity, so two live targets keep their own warm set instead of
	// rebuilding it whenever the recording pass changes.
	pbr_pipeline_sets map[u64]PbrPipelineSet
	// Pass-independent standard shader modules. Custom fragment modules are owned by MaterialShader.
	pbr_vertex_module                 vulkan.ShaderModule
	pbr_default_fragment_module       vulkan.ShaderModule
	pbr_lean_fragment_module          vulkan.ShaderModule
	pbr_mobile_fragment_module        vulkan.ShaderModule
	pbr_mobile_opaque_fragment_module vulkan.ShaderModule
	pbr_instanced_vertex_module       vulkan.ShaderModule
	// Fragment stage for the PBR depth prepass: no colour output, so the pipeline writes depth only.
	pbr_depth_fragment_module     vulkan.ShaderModule
	pbr_instanced_pipeline        Pipeline
	pbr_instanced_double_pipeline Pipeline
	pbr_instanced_blend_pipeline  Pipeline
	pending_submits               []PendingSubmit
	custom_metrics                map[string]f64
	// frames is a borrowed slice of Device.frame_groups[frame_group].slots. Device owns the slots
	// and their command buffers; the renderer only records into them.
	frames      []FrameSlot
	frame_group int = -1
	// Current capacity of the per-frame upload buffers. It starts at initial_geometry_capacity() and
	// only grows; see ensure_geometry_capacity.
	geometry          GeometryCapacity
	batch             Batch
	mesh_vertices     []Vertex
	mesh_indices      []u32
	mesh_draws        []MeshDraw
	transparent_draws []MeshDraw
	// Soft particle batches wait for the HDR window's depth-sampling pass; they are not part of the
	// scene pass's transparent list.
	soft_draws []MeshDraw
	// Legacy window soft resources: the scene depth is sampled from the swapchain pass's own depth
	// image. Empty on HDR (the window scene owns its copy) and on multisample windows.
	legacy_soft                SoftParticles
	instanced_draws            []InstancedDraw
	instances                  []Instance
	cached_draws               []CachedDraw
	cached_instanced_draws     []CachedInstancedDraw
	lit_draws                  []LitDraw
	lit_instanced_draws        []LitInstancedDraw
	lit_masked_draws           []LitDraw
	lit_instanced_masked_draws []LitInstancedDraw
	gpu_instanced_draws        []GpuInstancedDraw
	indirect_draws             []IndirectDraw
	indirect_commands          []IndirectCommand
	culled_draws               []CulledDraw
	custom_draws               []CustomDraw
	// The pass world geometry (sky, PBR, custom world shaders) is built for. Legacy and direct-LDR
	// modes point at the swapchain pass; HDR PBR points at the internal RGBA16F scene pass.
	pass_counter       u64
	world_pass         PassIdentity
	world_samples      u32
	active_custom_pass PassIdentity
	sprite_draws       []SpriteDraw
	// Sprite batches recorded into the HDR scene pass instead of the overlay, so
	// post processing sees them; see draw_sprites_scene.
	scene_sprite_draws []SpriteDraw
	sprite_instances   []SpriteInstance
	// Fragment shaders for custom sprite materials, keyed by a stable id. Their pipelines live in
	// the target pipeline caches.
	sprite_materials     map[u64]SpriteMaterialRecord
	sprite_material_next u64
	// SDF glows: world-space billboards in the scene pass, pixel-space ones in the
	// overlay (glow_2d_draws) or in the scene pass (glow_2d_scene_draws). They share
	// the sprite instance buffer, so glow_instances holds their placement and style.
	glow_instances      []SpriteInstance
	glow_draws          []GlowDraw
	glow_2d_draws       []GlowDraw
	glow_2d_scene_draws []GlowDraw
	frame_stats         FrameStats
	// tile_stats is tiles, lights in the fullest tile and a compatibility value kept at 0 for the
	// last recorded view; light_tile_stats() exposes it for tests.
	tile_stats [3]int
	// Reused bucket scratch for fill_light_tiles and scene light packing, so the common path does
	// not allocate every frame.
	tile_lists           [][]u32
	tile_scratch         []f32
	scene_light_scratch  []f32
	frame_meter          FrameMeter
	last_gpu_ms          f32
	timestamps_supported bool
	capture_buffer       Buffer
	capture_width        u32
	capture_height       u32
	capture_pending      bool
	capture_ready        bool
	frame_index          int
	image_index          u32
	timers               map[string]f32
	debug_label_depth    int
	async_uploads        []&AsyncUploadState
	// Budgeted asset streaming (stream.v): queued jobs, transfer slots and delivered assets.
	stream_queue      []StreamJob
	stream_slots      []StreamSlot
	streamed_meshes   []StreamedMesh
	streamed_textures []StreamedTexture
	streamed_buffers  []StreamedBuffer
	stream_budget     u64
	stream_bytes      u64
	stream_next_id    u64
	stream_enqueued   int
	stream_completed  int
	stream_cancelled  int
	stream_ticks      int
	last_present_time time.Time
	last_present_set  bool
	frame_active      bool
	target_active     bool
	// A frame batch (begin_frame .. end_frame) records every view into one command buffer and submits
	// it once, so a frame with several target views and a window pass costs one submit and one fence
	// wait instead of one submit per view.
	batch_open    bool
	batch_slot    int
	batch_present bool
	// Whether a view recorded into the batch since it opened or since the last readback flush. A batch
	// that ends on a readback has nothing left to submit.
	batch_dirty bool
	// How much of the slot's upload buffers the views in the current batch use; see begin_view_regions.
	geometry_cursor GeometryCursor
	// Graphics frame submissions and fence waits, for tests and diagnostics. A batched frame adds one
	// submission and one slot wait; an unbatched frame adds one of each per view, plus a blocking wait
	// after a submission when the view does not defer and when it reads back. A slot wait counts even
	// when the fence was already signalled, so the count is a property of the frame, not of how busy the
	// GPU happened to be.
	frame_submits     u64
	frame_fence_waits u64
	offscreen_width   u32
	offscreen_height  u32
	destroyed         bool
	// Out-of-date recoveries so far, split by the call the driver reported them from.
	acquire_recoveries int
	present_recoveries int
	// suboptimal_presents counts VK_SUBOPTIMAL_KHR results. Presentation still succeeded, so the
	// renderer keeps the swapchain instead of rebuilding every frame; the counter is for diagnostics
	// and a single log line confirms the surface is not thrashing the swapchain.
	suboptimal_presents int
	// surface_lost is set when the native window surface disappeared (for example when an Android
	// activity is backgrounded) or when the driver reported VK_ERROR_SURFACE_LOST_KHR. The next
	// window frame rebuilds the surface and swapchain before it acquires an image.
	surface_lost bool
	// Test seams: make the next frame recover as if the driver had reported out-of-date here.
	fake_acquire_out_of_date bool
	fake_present_out_of_date bool
}

// create_renderer creates a windowed renderer with the default options. It is the shortest path for
// examples and apps that do not need to tune frame pacing, MSAA or present mode.
pub fn create_renderer(window &Window) !&Renderer {
	return create_renderer_with_options(window, RendererOptions{})
}

// create_renderer_with_options creates a windowed renderer with explicit frames-in-flight, sample
// count and present-mode policy. Use it when the defaults do not fit the display or the performance
// target.
pub fn create_renderer_with_options(window &Window, options RendererOptions) !&Renderer {
	return create_renderer_from_provider_with_options(window, options)
}

// Creates a windowed renderer from any backend that can provide a Vulkan surface. The X11 Window
// and SdlWindow both satisfy SurfaceProvider, so changing the window backend does not change the
// renderer, swapchain or draw paths.
pub fn create_renderer_from_provider(provider SurfaceProvider) !&Renderer {
	return create_renderer_from_provider_with_options(provider, RendererOptions{})
}

// Creates a windowed renderer with explicit options for any SurfaceProvider backend. The X11 Window
// and SdlWindow both satisfy the interface; options are copied so resize and recreation keep the
// same policy. The renderer owns the Device it creates and destroys it after its own resources.
pub fn create_renderer_from_provider_with_options(provider SurfaceProvider, options RendererOptions) !&Renderer {
	effective := resolve_renderer_options(options)!
	mut device := create_device(provider, DeviceOptions{
		app_name: provider.title()
	})!
	mut ok := false
	defer {
		if !ok {
			device.destroy() or {}
		}
	}
	surface := device.primary_surface()
	mut r := create_renderer_on_device(device, surface, effective)!
	r.owns_device = true
	ok = true
	return r
}

// Creates a renderer that borrows an existing public Device and Surface. The device is shared by all
// renderers created from it; the surface must come from that device and outlive this renderer. The
// caller must destroy every renderer before Device.destroy.
pub fn create_renderer_on_device(device &Device, surface &Surface, options RendererOptions) !&Renderer {
	if device.kind != .vulkan {
		return error('create_renderer_on_device needs a Vulkan Device')
	}
	if device.headless {
		return error('create_renderer_on_device needs a windowed Device')
	}
	if device.destroyed || surface.destroyed {
		return error('create_renderer_on_device called after destroy')
	}
	if surface.device != device {
		return error('create_renderer_on_device: surface belongs to a different device')
	}
	effective := resolve_renderer_options(options)!
	return create_renderer_impl(surface.provider, effective, device, surface)
}

// create_world_pipelines builds the sky and world pipeline set for the current pass. Creation is
// eager by default; precompile_pipelines=false defers it to the first window view.
fn (mut r Renderer) create_world_pipelines() ! {
	if r.pipelines_ready {
		return
	}
	world_target := pipeline_target(r.world_pass,
		if r.options.hdr { vulkan.Format.r16_g16_b16_a16_sfloat } else { r.swapchain.format },
		if r.options.depth { r.depth_format } else { vulkan.Format.undefined }, r.world_samples)
	if r.sky_pipeline.handle == vulkan.Pipeline(0) {
		r.sky_pipeline = create_sky_pipeline(r.device, world_target, r.scene_layout)!
	}
	r.precompile_world_pipelines(world_target)!
	r.pipelines_ready = true
}

// precompile_world_pipelines builds the scene set for the current options. PBR uses the world cache;
// the legacy path uses the main cache. Direct-LDR PBR also draws the 2D overlay in the swapchain
// scene pass, so its world cache includes the 2D batch pipelines.
fn (mut r Renderer) precompile_world_pipelines(target PipelineTarget) ! {
	r.pipeline_cache.mobile = r.options.mobile
	r.world_pipeline_cache.mobile = r.options.mobile
	if r.options.pbr {
		kinds := if r.options.pbr_ldr {
			legacy_world_pipeline_kinds()
		} else {
			world_pipeline_kinds()
		}
		precompile_pipelines(mut r.world_pipeline_cache, r.device, target, r.descriptor_layout,
			r.scene_layout, kinds)!
	} else {
		precompile_pipelines(mut r.pipeline_cache, r.device, target, r.descriptor_layout,
			r.scene_layout, legacy_world_pipeline_kinds())!
	}
}

// create_renderer_impl is the shared windowed-renderer setup used by every public constructor. It
// creates the swapchain, frame slots, layouts, pools and optional HDR window scene, and cleans up
// partially created state if any step fails.
fn create_renderer_impl(provider SurfaceProvider, options RendererOptions, device &Device, surface &Surface) !&Renderer {
	if options.frames_in_flight < 1 || options.frames_in_flight > 3 {
		return error('frames_in_flight must be 1..3')
	}
	mut r := &Renderer{}
	r.owner_thread = sync.thread_id()
	r.sprite_materials = map[u64]SpriteMaterialRecord{}
	mut ok := false
	defer {
		if !ok {
			r.destroy()
		}
	}
	// A performance harness can ask for a different present mode for the whole process; the caller's
	// options stay authoritative whenever it is unset.
	mut with_present := options
	if override := present_mode_override() {
		with_present.present_mode = override
		debug_log('present mode override from environment: ${override}')
	}
	r.options = with_present
	r.low_shading = with_present.low_shading
	r.surface_provider = provider
	started := time.now()
	window_width, window_height := provider.size()
	requested_present := with_present.present_mode
	target_fps := if with_present.target_fps == 0 {
		'uncapped'
	} else {
		'${with_present.target_fps} Hz'
	}
	debug_log('window ${window_width}x${window_height} · ${with_present.frames_in_flight} frames · ${with_present.sample_count}x MSAA · present ${requested_present} · hdr ${with_present.hdr} · pbr ${with_present.pbr} · ssao ${with_present.ssao} · target ${target_fps}')
	r.device = device.gpu
	r.device_ref = device
	r.surface_ref = surface
	r.surface = surface.handle
	r.startup.instance_ms = device.instance_ms
	r.startup.device_ms = device.device_ms
	unsafe {
		device.renderers++
	}
	r.allocator = voidptr(&BufferAllocator{})
	r.descriptor_layout = create_descriptor_layout(r.device)!
	r.scene_layout = create_scene_layout(r.device)!
	r.pbr_material_layout = create_pbr_material_layout(r.device)!
	r.environment_layout = create_environment_layout(r.device)!
	r.gi_layout = create_gi_pbr_layout(r.device)!
	r.compute_layout = create_compute_layout(r.device)!
	r.cull_layout = create_cull_layout(r.device)!
	r.descriptor_pool = create_descriptor_pool(r.device)!
	swapchain_started := time.now()
	if surface.swapchain.handle == vulkan.SwapchainKHR(0) {
		swapchain_pass := r.next_pass_identity()
		device.ensure_surface_swapchain(surface, with_present, swapchain_pass)!
	}
	r.swapchain = &surface.swapchain
	if !options.hdr {
		r.window_attachments = create_window_attachments(r.device, r.swapchain,
			options.frames_in_flight, options.depth)!
	}
	r.startup.swapchain_ms = elapsed_ms(swapchain_started)
	// A surface that does not offer the requested mode falls back to FIFO. Record the mode the
	// swapchain actually uses so present_mode() reports it and set_present_mode can return to it.
	if actual := present_mode_from_vulkan(r.swapchain.present_mode) {
		r.options.present_mode = actual
	}
	r.depth_format = r.swapchain.depth_format
	pipeline_started := time.now()
	if options.hdr {
		pass := r.next_pass_identity()
		overlay_pass := r.next_pass_identity()
		r.window_scene = create_window_scene(r.device, r.swapchain, r.descriptor_pool,
			r.descriptor_layout, r.scene_layout, options.frames_in_flight, r.swapchain.samples,
			r.options.render_scale, pass, overlay_pass, r.postfx_shader)!
		r.world_pass = r.window_scene.pass
		r.world_samples = r.window_scene.samples
	} else {
		r.world_pass = r.swapchain.pass
		r.world_samples = r.swapchain.samples
	}
	if options.precompile_pipelines {
		r.create_world_pipelines()!
		debug_log('world pipelines precompiled in ${elapsed_ms(pipeline_started):.2f} ms')
	}
	r.startup.pipelines_ms = elapsed_ms(pipeline_started)
	resources_started := time.now()
	r.command_pool = create_command_pool(r.device)!
	r.staging = create_staging_ring(2, r.allocator)!
	unsafe {
		device.ensure_frame_resources()!
		r.frame_group = device.create_frame_group(with_present.frames_in_flight, r.scene_layout)!
	}
	r.frames = device.frame_groups[r.frame_group].slots
	r.geometry = initial_geometry_capacity()
	r.timestamps_supported = r.frames.len > 0 && r.frames[0].query_pool != vulkan.QueryPool(0)
	r.last_gpu_ms = -1
	r.white = create_texture(r.device, r.descriptor_layout, r.command_pool,
		mut r.staging, 1, 1, [u8(255), 255, 255, 255])!
	r.track_texture(mut r.white)
	r.update_scene_ao_bindings()
	r.default_shadow = create_texture(r.device, r.descriptor_layout,
		r.command_pool, mut r.staging, 1, 1, [u8(255), 255, 255, 255])!
	r.track_texture(mut r.default_shadow)
	r.pbr_flat_normal = create_texture(r.device, r.descriptor_layout,
		r.command_pool, mut r.staging, 1, 1, [u8(128), 128, 255, 255])!
	r.track_texture(mut r.pbr_flat_normal)
	r.pbr_black = create_texture(r.device, r.descriptor_layout,
		r.command_pool, mut r.staging, 1, 1, [u8(0), 0, 0, 255])!
	r.track_texture(mut r.pbr_black)
	r.pbr_neutral_orm = create_texture(r.device, r.descriptor_layout,
		r.command_pool, mut r.staging, 1, 1, [u8(255), 255, 0, 255])!
	r.track_texture(mut r.pbr_neutral_orm)
	r.default_environment_prefiltered = create_texture(r.device,
		r.descriptor_layout, r.command_pool, mut r.staging, 1, 1, [u8(0), 0, 0, 255])!
	r.track_texture(mut r.default_environment_prefiltered)
	r.default_environment_brdf = create_texture(r.device, r.descriptor_layout,
		r.command_pool, mut r.staging, 1, 1, [u8(0), 0, 0, 255])!
	r.track_texture(mut r.default_environment_brdf)
	r.default_environment_descriptor = create_environment_descriptor(r.device, r.descriptor_pool,
		r.environment_layout, &r.default_environment_prefiltered, &r.default_environment_brdf)!
	r.init_gi_pbr_fallback()!
	r.light_view_projection = mat4_identity()
	r.active_descriptor = r.white.descriptor
	if options.hdr {
		// The tonemap always samples an AO image; the white texture keeps AO off until the pass exists.
		r.rebuild_window_tonemap_sets([])!
	}
	if r.swapchain.ssao_path {
		ao_pass := r.next_pass_identity()
		if options.hdr {
			r.ssao_window = create_window_ssao_hdr(r, ao_pass, SsaoSettings{})!
			// The PBR shader applies screen AO to IBL, so its tonemap samples a white image. The
			// HDR path without PBR has no IBL shader and keeps the tonemap multiply.
			tonemap_ao := if options.pbr { []Texture{} } else { r.ssao_window.ao_textures }
			r.rebuild_window_tonemap_sets(tonemap_ao)!
		} else {
			composite_pass := r.next_pass_identity()
			r.ssao_window = create_window_ssao(r, r.swapchain, ao_pass, composite_pass,
				SsaoSettings{})!
		}
	}
	r.update_scene_ao_bindings()
	if r.swapchain.ssao_path && options.ssao {
		debug_log('SSAO active · ${if r.ssao_window.settings.full_resolution {
			'full resolution'
		} else {
			'half resolution'
		}} · ${r.ssao_window.settings.samples} taps')
	}
	if !r.swapchain.ssao_path && options.ssao {
		// Without 4x MSAA the pass cannot run. Keep the rest of the renderer working instead of
		// failing creation.
		debug_log('SSAO skipped · needs 4x MSAA · running without ambient occlusion')
	}
	r.width = r.swapchain.extent.width
	r.height = r.swapchain.extent.height
	// The capture buffer is allocated on the first request_capture(), not here. Most window
	// applications never capture a frame, so a full-size RGBA8 readback would be dead memory.
	r.caps = build_caps(r.device, r.swapchain)
	r.startup.resources_ms = elapsed_ms(resources_started)
	r.startup.device_name = r.caps.device_name
	r.startup.pipeline_cache_path = r.device.pipeline_cache_path
	r.startup.pipeline_cache_loaded_bytes = r.device.pipeline_cache_bytes
	r.startup.total_ms = elapsed_ms(started)
	debug_log('ready · ${r.caps.device_name} · ${r.width}x${r.height} · ${r.swapchain.samples}x MSAA · present ${r.options.present_mode} · startup ${r.startup.total_ms:.2f} ms')
	debug_log('startup · instance ${r.startup.instance_ms:.2f} ms · device ${r.startup.device_ms:.2f} ms · swapchain ${r.startup.swapchain_ms:.2f} ms · pipelines ${r.startup.pipelines_ms:.2f} ms · resources ${r.startup.resources_ms:.2f} ms')
	unsafe {
		surface.renderer = r
	}
	ok = true
	return r
}

// A renderer with no window, surface or swapchain. It can sample textures and render into offscreen
// targets exactly like a window renderer, but begin_view, resize and capture() report that
// they need a swapchain. This is what lets tests render without X11 or a driver surface.
pub fn create_headless_renderer() !&Renderer {
	return create_headless_renderer_with_options(RendererOptions{})
}

// Headless creation keeps the same draw paths and options, but has no surface or swapchain. The
// renderer owns the headless Device it creates and destroys it with the rest of its resources.
pub fn create_headless_renderer_with_options(options RendererOptions) !&Renderer {
	effective := resolve_renderer_options(options)!
	mut device := create_headless_device(DeviceOptions{
		app_name: 'neomys headless'
	})!
	mut ok := false
	defer {
		if !ok {
			device.destroy() or {}
		}
	}
	mut r := create_headless_renderer_on_device(device, effective)!
	r.owns_device = true
	ok = true
	return r
}

// create_headless_renderer_on_device creates a renderer that borrows a public headless Device. The
// caller must destroy every renderer before Device.destroy.
pub fn create_headless_renderer_on_device(device &Device, options RendererOptions) !&Renderer {
	if device.kind != .vulkan {
		return error('create_headless_renderer_on_device needs a Vulkan Device')
	}
	if !device.headless {
		return error('create_headless_renderer_on_device needs a headless Device')
	}
	if device.destroyed {
		return error('create_headless_renderer_on_device called after destroy')
	}
	if options.frames_in_flight < 1 || options.frames_in_flight > 3 {
		return error('frames_in_flight must be 1..3')
	}
	effective := resolve_renderer_options(options)!
	mut r := &Renderer{}
	r.owner_thread = sync.thread_id()
	r.sprite_materials = map[u64]SpriteMaterialRecord{}
	r.options = effective
	r.low_shading = effective.low_shading
	started := time.now()
	debug_log('headless · ${effective.frames_in_flight} frames · ${effective.sample_count}x MSAA · hdr ${effective.hdr} · pbr ${effective.pbr}')
	mut ok := false
	defer {
		if !ok {
			r.destroy()
		}
	}
	r.device = device.gpu
	r.device_ref = device
	r.startup.instance_ms = device.instance_ms
	r.startup.device_ms = device.device_ms
	unsafe {
		device.renderers++
	}
	r.allocator = voidptr(&BufferAllocator{})
	r.depth_format = choose_depth_format(r.device)!
	r.descriptor_layout = create_descriptor_layout(r.device)!
	r.scene_layout = create_scene_layout(r.device)!
	r.pbr_material_layout = create_pbr_material_layout(r.device)!
	r.environment_layout = create_environment_layout(r.device)!
	r.gi_layout = create_gi_pbr_layout(r.device)!
	r.compute_layout = create_compute_layout(r.device)!
	r.cull_layout = create_cull_layout(r.device)!
	r.descriptor_pool = create_descriptor_pool(r.device)!
	r.command_pool = create_command_pool(r.device)!
	r.staging = create_staging_ring(2, r.allocator)!
	unsafe {
		device.ensure_frame_resources()!
		r.frame_group = device.create_frame_group(effective.frames_in_flight, r.scene_layout)!
	}
	r.frames = device.frame_groups[r.frame_group].slots
	r.geometry = initial_geometry_capacity()
	r.timestamps_supported = r.frames.len > 0 && r.frames[0].query_pool != vulkan.QueryPool(0)
	r.last_gpu_ms = -1
	r.white = create_texture(r.device, r.descriptor_layout, r.command_pool,
		mut r.staging, 1, 1, [u8(255), 255, 255, 255])!
	r.track_texture(mut r.white)
	r.update_scene_ao_bindings()
	r.default_shadow = create_texture(r.device, r.descriptor_layout,
		r.command_pool, mut r.staging, 1, 1, [u8(255), 255, 255, 255])!
	r.track_texture(mut r.default_shadow)
	r.pbr_flat_normal = create_texture(r.device, r.descriptor_layout,
		r.command_pool, mut r.staging, 1, 1, [u8(128), 128, 255, 255])!
	r.track_texture(mut r.pbr_flat_normal)
	r.pbr_black = create_texture(r.device, r.descriptor_layout,
		r.command_pool, mut r.staging, 1, 1, [u8(0), 0, 0, 255])!
	r.track_texture(mut r.pbr_black)
	r.pbr_neutral_orm = create_texture(r.device, r.descriptor_layout,
		r.command_pool, mut r.staging, 1, 1, [u8(255), 255, 0, 255])!
	r.track_texture(mut r.pbr_neutral_orm)
	r.default_environment_prefiltered = create_texture(r.device,
		r.descriptor_layout, r.command_pool, mut r.staging, 1, 1, [u8(0), 0, 0, 255])!
	r.track_texture(mut r.default_environment_prefiltered)
	r.default_environment_brdf = create_texture(r.device, r.descriptor_layout,
		r.command_pool, mut r.staging, 1, 1, [u8(0), 0, 0, 255])!
	r.track_texture(mut r.default_environment_brdf)
	r.default_environment_descriptor = create_environment_descriptor(r.device, r.descriptor_pool,
		r.environment_layout, &r.default_environment_prefiltered, &r.default_environment_brdf)!
	r.init_gi_pbr_fallback()!
	r.light_view_projection = mat4_identity()
	r.active_descriptor = r.white.descriptor
	r.caps = build_caps(r.device, Swapchain{})
	r.startup.resources_ms = elapsed_ms(started)
	r.startup.device_name = r.caps.device_name
	r.startup.pipeline_cache_path = r.device.pipeline_cache_path
	r.startup.pipeline_cache_loaded_bytes = r.device.pipeline_cache_bytes
	r.startup.total_ms = elapsed_ms(started)
	debug_log('headless ready · ${r.caps.device_name} · timestamps ${r.caps.timestamp_supported} · startup ${r.startup.total_ms:.2f} ms')
	ok = true
	return r
}

// startup_stats reports the creation-stage timings and the persisted pipeline-cache file that was
// used. It is captured once and does not change during the renderer's life.
pub fn (r &Renderer) startup_stats() StartupStats {
	return r.startup
}

// pass_timings returns the named GPU phases measured in the last completed frame in this renderer's
// frame slot. It is empty when the device has no timestamp support or no named pass was recorded.
pub fn (r &Renderer) pass_timings() []PassTiming {
	return r.last_pass_timings.clone()
}

// gpu_pass_begin starts a named GPU phase at a render-pass boundary. The renderer uses it at its
// fixed scene/SSAO/overlay/post boundaries; the slot's recorder writes the timestamp pair.
fn (mut r Renderer) gpu_pass_begin(name string) {
	r.frames[r.frame_index].recorder.marker_begin(name)
}

// gpu_pass_end closes the named GPU phase opened by gpu_pass_begin, writing its ending timestamp when
// timestamp queries are available.
fn (mut r Renderer) gpu_pass_end() {
	r.frames[r.frame_index].recorder.marker_end()
}

// read_frame_queries reads this slot's total and per-pass times; the slot's recorder clears the
// markers when the slot is recorded again. The slot's fence is already signalled.
fn (mut r Renderer) read_frame_queries(recorder &FrameRecorder) {
	if recorder.query_pool == vulkan.QueryPool(0) || !recorder.query_used {
		return
	}
	mut stamps := [u64(0), 0]!
	if vulkan.get_query_pool_results(r.device.handle, recorder.query_pool, 0, 2,
		u32(sizeof(u64) * 2), unsafe { voidptr(&stamps[0]) }, u64(sizeof(u64)),
		vulkan.query_result_64_bit) == .success && stamps[1] >= stamps[0] {
		r.last_gpu_ms = f32(stamps[1] - stamps[0]) * r.device.timestamp_period / 1_000_000.0
	}
	r.last_pass_timings = recorder.pass_timings(r.device)
}

// uses_dynamic_rendering reports whether the device uses Vulkan 1.3 dynamic rendering. Every
// rendering path, including shadow submissions, records that way.
pub fn (r &Renderer) uses_dynamic_rendering() bool {
	return r.device.dynamic_rendering
}

// is_lost reports whether the renderer has seen VK_ERROR_DEVICE_LOST. Loss is sticky: frame and
// resource calls reject from then on, and destroy() remains the only useful operation.
pub fn (r &Renderer) is_lost() bool {
	return r.lost
}

// owner_thread_id reports the thread that created the renderer. is_owner_thread is the checked
// query; mutating calls assert it and panic with this id in the message when used from elsewhere.
pub fn (r &Renderer) owner_thread_id() u64 {
	return r.owner_thread
}

// is_owner_thread reports whether the calling thread may mutate the renderer. A zero-value Renderer
// has no owner and answers true; renderers from every create_* function always have one.
pub fn (r &Renderer) is_owner_thread() bool {
	return r.owner_thread == 0 || sync.thread_id() == r.owner_thread
}

// check_owner_thread enforces the single-thread contract at public mutation boundaries. It is a hard
// assertion, not a debug-only check: concurrent calls can corrupt Vulkan state before any later
// validation error names the real cause.
fn (r &Renderer) check_owner_thread() {
	if r.owner_thread == 0 {
		return
	}
	caller := sync.thread_id()
	if caller != r.owner_thread {
		panic('neomys: renderer used from thread ${caller}, but it is owned by thread ${r.owner_thread}; all renderer calls must come from the creating thread')
	}
}

// create_render_target creates an RGBA8 offscreen target with one sample, depth and readback. Use
// create_render_target_with_options for HDR formats, MSAA or lighter targets.
pub fn (mut r Renderer) create_render_target(width u32, height u32) !RenderTarget {
	return r.create_render_target_samples(width, height, 1)
}

// samples = 4 gives a 4x MSAA colour/depth pair that resolves into a sampleable, readback-able image.
pub fn (mut r Renderer) create_render_target_samples(width u32, height u32, samples u32) !RenderTarget {
	return r.create_render_target_with_options(width, height, RenderTargetOptions{
		samples: samples
	})
}

// Creates an offscreen target with an explicit colour format and sample count. RGBA16F targets are
// linear HDR: use tonemap_pixels to read them back.
pub fn (mut r Renderer) create_render_target_with_options(width u32, height u32,
	options RenderTargetOptions) !RenderTarget {
	r.check_owner_thread()
	if r.lost {
		return error('create_render_target called after device loss')
	}
	if r.destroyed {
		return error('create_render_target called after destroy')
	}
	debug_log('creating render target ${width}x${height} samples=${options.samples} format=${options.color_format} depth=${options.depth} readback=${options.readback}')
	pass := r.next_pass_identity()
	post_pass := if options.color_format != .rgba16_sfloat {
		r.next_pass_identity()
	} else {
		PassIdentity(0)
	}
	mut target := create_render_target(r.device, r.allocator, r.descriptor_layout, r.scene_layout,
		r.depth_format, width, height, options.samples,
		options.color_format, options.depth, options.readback, pass, post_pass)!
	r.track_texture(mut target.texture)
	if options.depth {
		r.track_texture(mut target.depth_texture)
	}
	token := r.resources.register(.render_target)
	target.resource_id = token.id
	target.resource_generation = token.generation
	return target
}

// destroy_render_target releases an offscreen target after checking that no material still references
// its colour or depth texture. It waits for the GPU before freeing images and buffers.
pub fn (mut r Renderer) destroy_render_target(mut target RenderTarget) ! {
	r.check_owner_thread()
	if r.destroyed || target.destroyed {
		return
	}
	r.check_not_recording('destroy_render_target')!
	if !r.resources.valid(target.token(), .render_target) {
		return error('destroy_render_target: target handle is stale')
	}
	colour_uses := r.texture_use_count(target.texture)
	if colour_uses > 0 {
		return error('destroy_render_target: colour texture is still referenced by ${colour_uses} material(s)')
	}
	if target.depth_format != .undefined {
		depth_uses := r.texture_use_count(target.depth_texture)
		if depth_uses > 0 {
			return error('destroy_render_target: depth texture is still referenced by ${depth_uses} material(s)')
		}
	}
	r.device.wait_idle()!
	r.device.clear_classic_framebuffers()
	r.destroy_pbr_pipelines_for(target.pass)
	r.resources.release(target.token(), .render_target)
	r.resources.release(target.texture.token(), .texture)
	if r.texture_count > 0 {
		r.texture_count--
	}
	if target.depth_format != .undefined {
		r.resources.release(target.depth_texture.token(), .texture)
		if r.texture_count > 0 {
			r.texture_count--
		}
	}
	mut readback := target.readback
	target.readback = Buffer{}
	target.destroy(r.device)
	r.defer_buffer(mut readback)
	target.texture.destroyed = true
	if target.depth_format != .undefined {
		target.depth_texture.destroyed = true
	}
	target.destroyed = true
}

// Starts the SSAO-style post pass for a single-sample target. The colour image is loaded, not cleared,
// and the target's sampled depth remains in shader-read layout from the scene view. Record custom
// fullscreen draws, then end the post view.
fn (mut r Renderer) begin_target_post_view(mut view View) ! {
	r.check_owner_thread()
	target := view.target
	if r.destroyed {
		return error('begin_view called after destroy')
	}
	if r.lost {
		return error('begin_view called after device loss')
	}
	if r.frame_active {
		return error('begin_view called while a frame is active')
	}
	if target.destroyed {
		return error('begin_view: render target was destroyed')
	}
	if target.samples != 1 {
		return error('begin_view needs a single-sample target')
	}
	if target.color_format == .rgba16_sfloat {
		return error('begin_view needs an RGBA8 target')
	}
	if !r.resources.valid(target.token(), .render_target) {
		return error('begin_view: render target handle is stale')
	}
	r.next_scene_slot(r.frame_index)!
	r.begin_view_regions(r.frame_index)
	frame := r.frames[r.frame_index]
	if r.batch_open {
		// The scene pass that filled this target is earlier in the same command buffer: its images
		// are already in shader-read layout, so no device idle is needed and the buffer keeps
		// recording.
		if r.frame_index != r.batch_slot {
			return error('begin_view: the frame batch is recording into another slot')
		}
		if view.readback && r.batch_present {
			// A post view reads its pixels back, and that copy cannot follow the acquired image.
			return error('begin_view: a readback view cannot follow the window view in a frame batch')
		}
		r.batch_dirty = true
	} else {
		r.device.wait_idle()!
		r.frames[r.frame_index].recorder.begin(frame.cmd, frame.query_pool, 'post')!
	}
	r.frames[r.frame_index].recorder.enter_attachments(PassImages{
		color:      target.image
		color_from: .shader_read_only_optimal
	})
	target_color_format := texture_format(TextureOptions{
		format: target.color_format
	})
	attachments := DynamicAttachments{
		color_view:    target.view
		color_layout:  .color_attachment_optimal
		color_format:  target_color_format
		color_samples: vulkan.sample_count_1_bit
		area:          vulkan.Rect2D{
			offset: vulkan.Offset2D{}
			extent: vulkan.Extent2D{
				width:  target.width
				height: target.height
			}
		}
		clear_color:   [f32(0.0), 0.0, 0.0, 1.0]!
		load_color:    true
	}
	r.gpu_pass_begin('post')
	r.frames[r.frame_index].recorder.begin_pass(attachments)!
	r.custom_draws.clear()
	r.frame_stats = FrameStats{}
	r.offscreen_width = target.width
	r.offscreen_height = target.height
	r.active_custom_pass = target.post_pass
	r.frame_active = true
	r.target_active = true
	view.active = true
}

// end_target_post_view finishes a target post pass, submits it and returns the pixels when the view
// requested readback. It is the second half of an SSAO-style post chain.
fn (mut r Renderer) end_target_post_view(mut view View) ![]u8 {
	r.check_owner_thread()
	target := view.target
	if !r.frame_active || !r.target_active {
		return error('end_view called without an active post view')
	}
	defer {
		r.frame_active = false
		r.target_active = false
		view.active = false
	}
	if target.destroyed {
		return error('end_view: render target was destroyed')
	}
	if !r.resources.valid(target.token(), .render_target) {
		return error('end_view: render target handle is stale')
	}
	mut frame := r.frames[r.frame_index]
	r.write_scene(view, mut frame)!
	r.record_custom_draws(frame.cmd, frame)
	r.frames[r.frame_index].recorder.end_pass()
	r.frames[r.frame_index].recorder.leave_attachments(PassImages{
		color: target.image
	}, .shader_read_only_optimal, .undefined)
	r.gpu_pass_end()
	if r.batch_open {
		view.readback_pixels = []u8{}
		if !view.readback {
			// One pass of a larger command buffer: recording continues and end_frame submits once.
			return []u8{}
		}
		return r.flush_batch_readback(mut view, target, false)!
	}
	r.frames[r.frame_index].recorder.frame_end_timestamp()
	if view.readback {
		target.ensure_readback(r.device, r.allocator)!
		r.frames[r.frame_index].recorder.record_target_readback(target)
	}
	r.frames[r.frame_index].recorder.finish('post')!
	r.submit_target_frame(frame, 'post', true)!
	r.read_frame_queries(r.frames[r.frame_index].recorder)
	if !view.readback {
		// Do not leave an older frame's pixels behind for a caller that switched readback off.
		view.readback_pixels = []u8{}
		return []u8{}
	}
	return r.copy_target_readback(mut view, target, false)
}

// present_frame submits the finished window frame with the swapchain semaphores, presents it and applies
// the out-of-date recovery. Callers advance the frame slot and record the meter.
fn (mut r Renderer) present_frame(frame FrameSlot, image_index u32) ! {
	r.device.reset_fence(frame.in_flight)
	done := r.swapchain.render_done[int(image_index)]
	submit_result := r.device.submit_present(frame.cmd, frame.image_available, done,
		frame.in_flight)
	if submit_result != .success {
		if submit_result == .error_device_lost {
			r.lost = true
			debug_log('device lost while submitting a frame')
		}
		return error('vkQueueSubmit failed: ${submit_result}')
	}
	r.frame_submits++
	if r.capture_pending {
		r.capture_pending = false
		r.capture_ready = true
	}
	swapchain := r.swapchain.handle
	mut index := image_index
	present := vulkan.PresentInfoKHR{
		s_type:               .present_info_khr
		wait_semaphore_count: 1
		p_wait_semaphores:    &done
		swapchain_count:      1
		p_swapchains:         &swapchain
		p_image_indices:      &index
	}
	presented := vulkan.queue_present_khr(r.device.queue, &present)
	trace_log('present image=${index} result=${presented}')
	r.last_present_time = time.now()
	r.last_present_set = true
	if presented == .error_device_lost {
		r.lost = true
		debug_log('device lost while presenting')
	}
	if presented != .success && presented != .suboptimal_khr
		&& presented != .error_out_of_date_khr && presented != .error_surface_lost_khr {
		debug_log('vkQueuePresentKHR failed: ${presented}')
		return error('vkQueuePresentKHR failed: ${presented}')
	}
	if presented == .suboptimal_khr {
		// VK_SUBOPTIMAL_KHR means the frame reached the display but the swapchain no longer matches
		// the surface exactly. Rebuilding here every frame stalls the pipeline and recomputes every
		// window pipeline on drivers that return it persistently (Android after a rotation). Present
		// the image and keep the swapchain until the driver reports OUT_OF_DATE or a real resize.
		r.suboptimal_presents++
		if r.suboptimal_presents == 1 {
			debug_log('present suboptimal; keeping swapchain (rebuild happens on out-of-date)')
		}
	} else if presented == .error_surface_lost_khr {
		r.surface_lost = true
		debug_log('surface lost while presenting; rebuilding next frame')
	} else if r.fake_present_out_of_date || presented == .error_out_of_date_khr {
		r.fake_present_out_of_date = false
		r.present_recoveries++
		debug_log('present out of date; rebuilding')
		r.recreate_swapchain() or {
			r.surface_lost = true
			debug_log('swapchain rebuild failed: ${err}; surface recovery pending')
		}
	}
}

// copy_target_readback copies the finished target image into host memory, stores it on the view and
// writes the test capture. Shared by the unbatched readback and the batch flush.
fn (mut r Renderer) copy_target_readback(mut view View, target &RenderTarget, capture bool) []u8 {
	size := int(u64(target.width) * u64(target.height) * u64(texture_format_bytes_per_pixel(target.color_format)))
	mut pixels := []u8{len: size}
	readback_started := time.now()
	unsafe {
		vmemcpy(pixels.data, target.readback.mapped, size)
	}
	r.frame_stats.readback_cpu_ns = u64(time.since(readback_started).nanoseconds())
	view.readback_pixels = pixels
	if capture && !view.hdr {
		write_test_capture(pixels, int(target.width), int(target.height), r.frame_stats.draw_calls)
	}
	return pixels
}

// check_not_recording rejects a resource change while a view is recording or a frame batch is open. It
// matters for a batch: between begin_frame and end_frame no view is active, but the open command buffer
// already references the resources its views recorded, and wait_idle does not cover an unsubmitted
// buffer. Every create/destroy path that could invalidate those resources calls it.
fn (r &Renderer) check_not_recording(what string) ! {
	if r.frame_active || r.target_active || r.batch_open {
		return error('${what} called while a frame is open')
	}
}

// wait_for_target_fps sleeps so a frame does not start before RendererOptions.target_fps allows it.
fn (mut r Renderer) wait_for_target_fps() {
	if r.options.target_fps > 0 && r.last_present_set {
		frame_ns := i64(1_000_000_000 / r.options.target_fps)
		elapsed := time.since(r.last_present_time).nanoseconds()
		if elapsed < frame_ns {
			time.sleep(time.Duration(frame_ns - elapsed))
		}
	}
}

// next_scene_slot gives the starting view its scene uniform. Every view in a batch needs its own because
// all the passes read SceneData when the command buffer executes; a single-view frame keeps slot 0.
fn (mut r Renderer) next_scene_slot(slot int) ! {
	if r.batch_open {
		r.frames[slot].active_scene++
	} else {
		r.frames[slot].active_scene = 0
	}
	index := r.frames[slot].active_scene
	if index >= frame_scene_capacity {
		return error('a frame batch records at most ${frame_scene_capacity} views')
	}
	if index >= r.frames[slot].scenes.len {
		// A view only needs its own uniform once a batch records it; single-view frames keep one.
		// The uniform and its descriptor set belong to the Device, like the rest of the frame slot.
		device := r.device_ref or { return error('frame slot has no Device') }
		scene_slot := create_scene_slot(r.device, device.allocator, device.frame_descriptor_pool,
			r.scene_layout)!
		r.frames[slot].scenes << scene_slot
		write_scene_ao(r.device, scene_slot.descriptor, r.scene_ao_texture(slot))
	}
}

// reset_draw_lists empties the per-pass draw lists a view fills between begin_pass and its draws.
fn (mut r Renderer) reset_draw_lists() {
	r.mesh_vertices.clear()
	r.mesh_indices.clear()
	r.mesh_draws.clear()
	r.transparent_draws.clear()
	r.soft_draws.clear()
	r.instanced_draws.clear()
	r.instances.clear()
	r.cached_draws.clear()
	r.cached_instanced_draws.clear()
	r.lit_draws.clear()
	r.lit_instanced_draws.clear()
	r.lit_masked_draws.clear()
	r.lit_instanced_masked_draws.clear()
	r.pbr_draws.clear()
	r.pbr_masked_draws.clear()
	r.pbr_blend_draws.clear()
	r.pbr_instanced_draws.clear()
	r.pbr_instanced_blend_draws.clear()
	r.gpu_instanced_draws.clear()
	r.indirect_draws.clear()
	r.indirect_commands.clear()
	r.culled_draws.clear()
	r.custom_draws.clear()
	r.sprite_draws.clear()
	r.scene_sprite_draws.clear()
	r.sprite_instances.clear()
	r.glow_draws.clear()
	r.glow_2d_draws.clear()
	r.glow_2d_scene_draws.clear()
	r.glow_instances.clear()
}

// begin_view_regions reserves the view's slice of the slot's upload buffers. Outside a batch each view
// starts at zero, exactly as before; inside one every view appends after the previous view, so passes
// already recorded in the same command buffer still read their own vertices at submit time.
fn (mut r Renderer) begin_view_regions(slot int) {
	if !r.batch_open {
		r.geometry_cursor = GeometryCursor{}
	}
	r.frames[slot].base_vertices = r.geometry_cursor.vertices
	r.frames[slot].base_indices = r.geometry_cursor.indices
	r.frames[slot].base_instances = r.geometry_cursor.instances
	r.frames[slot].base_sprites = r.geometry_cursor.sprites
	r.frames[slot].base_indirect = r.geometry_cursor.indirect
}

// begin_frame starts a batched frame: every view recorded until end_frame goes into one command buffer,
// which end_frame submits once, so the target passes and the window pass cost one submit and one fence
// wait per frame instead of one submit per view. The one fence wait is the slot wait here, which covers
// the frame that used this slot two frames ago; the batch never blocks on what it just submitted.
//
// A batch records at most frame_scene_capacity views. Target and post views come first and at most one
// window view ends the batch; a readback view must come before it. A readback view still returns its
// pixels: it submits what is recorded so far, copies them and reopens the command buffer for the rest
// of the frame.
//
// Destroying, resizing or re-uploading a resource is not allowed inside a batch, and neither is
// creating a material or an environment: the open command buffer may reference what they change. New
// meshes, textures and render targets between views are fine.
pub fn (mut r Renderer) begin_frame() ! {
	r.check_owner_thread()
	if r.destroyed {
		return error('begin_frame called after destroy')
	}
	if r.lost {
		return error('begin_frame called after device loss')
	}
	if r.batch_open {
		return error('begin_frame called while a frame batch is already open')
	}
	if r.frame_active || r.target_active {
		return error('begin_frame called while a view is active')
	}
	r.wait_for_target_fps()
	frame := r.frames[r.frame_index]
	r.wait_for_frame_slot(r.frame_index, 'the previous frame')!
	r.flush_deferred_buffers()!
	r.frames[r.frame_index].recorder.begin(frame.cmd, frame.query_pool, '')!
	r.batch_open = true
	r.batch_slot = r.frame_index
	r.batch_present = false
	r.batch_dirty = false
	// The first view of the batch takes scene slot 0; next_scene_slot increments from here.
	r.frames[r.frame_index].active_scene = -1
	r.geometry_cursor = GeometryCursor{}
	r.frame_meter.begin()
	debug_log('begin frame batch slot=${r.frame_index}')
}

// end_frame finishes the batched command buffer and submits it once. When a window view acquired an
// image during the batch the submission waits for it and presents; otherwise it is a plain submit. The
// fence wait for this submission happens at the next begin_frame on the same slot.
pub fn (mut r Renderer) end_frame() ! {
	r.check_owner_thread()
	if !r.batch_open {
		return error('end_frame called without begin_frame')
	}
	if r.frame_active || r.target_active {
		return error('end_frame called while a view is active')
	}
	if r.lost {
		r.batch_open = false
		return error('end_frame called after device loss')
	}
	slot := r.batch_slot
	mut frame := r.frames[slot]
	presenting := r.batch_present
	image_index := r.image_index
	if !presenting && !r.batch_dirty {
		// Every view was already submitted by a readback flush and the reopened buffer stayed empty.
		// Finishing it is enough; submitting it would add a fence round trip for no work.
		r.batch_open = false
		r.frame_meter.record_cpu()
		r.frames[slot].recorder.finish('') or { return err }
		r.frame_meter.record_gpu(r.last_gpu_ms)
		r.frame_index = (r.frame_index + 1) % r.frames.len
		return
	}
	r.frames[slot].recorder.frame_end_timestamp()
	r.frame_meter.record_cpu()
	r.frames[slot].recorder.finish('') or {
		r.batch_open = false
		return err
	}
	r.batch_open = false
	r.device.reset_fence(frame.in_flight)
	if !presenting {
		submit_result := r.device.submit_result(frame.cmd, frame.in_flight)
		if submit_result != .success {
			r.lost = true
			return error('vkQueueSubmit (frame batch) failed: ${submit_result}')
		}
		r.frame_submits++
		r.frame_index = (r.frame_index + 1) % r.frames.len
		r.frame_meter.record_gpu(r.last_gpu_ms)
		return
	}
	r.present_frame(frame, image_index)!
	r.frame_index = (r.frame_index + 1) % r.frames.len
	r.frame_meter.record_gpu(r.last_gpu_ms)
}

// flush_batch_readback submits what the batch has recorded so a view's pixels are ready, copies them,
// then reopens the command buffer for the rest of the frame. Upload regions restart at zero: everything
// before this point is already on the GPU.
fn (mut r Renderer) flush_batch_readback(mut view View, target &RenderTarget, capture bool) ![]u8 {
	// Backstop: both begin_view paths already reject this, because the copy would submit the recorded
	// window pass without waiting for the acquired image.
	if r.batch_present {
		return error('a frame batch cannot copy a readback after its window view')
	}
	slot := r.batch_slot
	target.ensure_readback(r.device, r.allocator)!
	r.frames[slot].recorder.frame_end_timestamp()
	r.frames[slot].recorder.record_target_readback(target)
	r.frames[slot].recorder.finish('')!
	submit_started := time.now()
	r.submit_target_frame(r.frames[slot], 'frame batch readback', true)!
	r.frame_stats.render_submit_wait_ns = u64(time.since(submit_started).nanoseconds())
	r.read_frame_queries(r.frames[slot].recorder)
	pixels := r.copy_target_readback(mut view, target, capture)
	r.frames[slot].recorder.begin(r.frames[slot].cmd, r.frames[slot].query_pool, '')!
	r.geometry_cursor = GeometryCursor{}
	r.batch_dirty = false
	return pixels
}

// Starts recording a frame into an offscreen target. Draws are the same calls as the window path;
// nothing is acquired or presented. end_view submits, waits and stores the pixels on the view.
fn (mut r Renderer) begin_target_scene_view(mut view View) ! {
	r.check_owner_thread()
	target := view.target
	if r.destroyed {
		return error('begin_view called after destroy')
	}
	if r.lost {
		return error('begin_view called after device loss')
	}
	if r.frame_active {
		return error('begin_view called while a frame is active')
	}
	if target.destroyed {
		return error('begin_view: render target was destroyed')
	}
	if !r.resources.valid(target.token(), .render_target) {
		return error('begin_view: render target handle is stale')
	}
	debug_log('begin target ${target.width}x${target.height} slot=${r.frame_index}')
	// Wait for this slot's earlier submission only: its command buffer, scene uniform buffer and
	// host-visible geometry buffers are about to be reused, and the slot's fence covers all of them.
	// A dependency on work submitted through another slot (a window frame sampling this target, for
	// instance) is ordered by the queue itself, so a device-wide idle would only add a round trip.
	r.next_scene_slot(r.frame_index)!
	r.begin_view_regions(r.frame_index)
	mut frame := r.frames[r.frame_index]
	if r.batch_open {
		// The batch opened this command buffer and already waited the slot's previous submission;
		// the view is one more pass recorded into it.
		if r.frame_index != r.batch_slot {
			return error('begin_view: the frame batch is recording into another slot')
		}
		if view.readback && r.batch_present {
			// The copy would have to submit the recorded window pass without waiting for the acquired
			// image, so a readback view must come before the window view.
			return error('begin_view: a readback view cannot follow the window view in a frame batch')
		}
		r.batch_dirty = true
	} else {
		r.wait_for_frame_slot(r.frame_index, 'the target frame slot')!
		// Retired buffers are freed only once the queue is idle: with a deferred submission still
		// in flight, a plain reap could free a buffer it is reading. The flush is a no-op when
		// nothing is waiting, so a steady frame pays nothing for it.
		r.flush_deferred_buffers()!
		r.frames[r.frame_index].recorder.begin(frame.cmd, frame.query_pool, '')!
	}
	// Mark the pass for PBR draws without building anything: a target that only draws legacy or 2D
	// geometry never pays for the four PBR variants; the first PBR draw builds its set.
	r.activate_pbr_pass(pipeline_target(target.pass, texture_format(TextureOptions{
		format: target.color_format
	}), target.depth_format, target.samples))
	has_depth := target.depth_format != .undefined
	color_view := if target.samples > 1 { target.msaa_view } else { target.view }
	r.frames[r.frame_index].recorder.enter_attachments(PassImages{
		color:       target.image
		color_from:  .shader_read_only_optimal
		multisample: if target.samples > 1 { target.msaa_image } else { vulkan.Image(0) }
		depth:       if has_depth { target.depth_image } else { vulkan.Image(0) }
		depth_from:  .shader_read_only_optimal
	})
	target_color_format := texture_format(TextureOptions{
		format: target.color_format
	})
	attachments := DynamicAttachments{
		color_view:     color_view
		color_layout:   .color_attachment_optimal
		resolve_view:   if target.samples > 1 { target.view } else { vulkan.ImageView(0) }
		depth_view:     if has_depth { target.depth_view } else { vulkan.ImageView(0) }
		depth_layout:   .depth_stencil_attachment_optimal
		color_format:   target_color_format
		resolve_format: if target.samples > 1 {
			target_color_format
		} else {
			vulkan.Format.undefined
		}
		depth_format:   target.depth_format
		color_samples:  target.samples
		depth_samples:  target.samples
		area:           vulkan.Rect2D{
			offset: vulkan.Offset2D{}
			extent: vulkan.Extent2D{
				width:  target.width
				height: target.height
			}
		}
		clear_color:    view.clear
		clear_depth:    1.0
		has_resolve:    target.samples > 1
		has_depth:      has_depth
	}
	r.gpu_pass_begin('scene')
	r.frames[r.frame_index].recorder.begin_pass(attachments)!
	r.batch.begin(r.white.descriptor)
	r.reset_draw_lists()
	// A target can have a different aspect than the view that configured the sky camera, especially
	// after use_scene. Refresh it before the scene uniform is written.
	view.refresh_sky_aspect()
	r.write_scene(view, mut frame)!
	r.frame_stats = FrameStats{}
	r.sky_pending = false
	r.active_descriptor = r.white.descriptor
	r.offscreen_width = target.width
	r.offscreen_height = target.height
	r.active_custom_pass = target.pass
	r.frame_active = true
	r.target_active = true
	view.active = true
	if !r.batch_open {
		r.frame_meter.begin()
	}
}

// wait_for_frame_slot waits for everything submitted through one frame slot and reads its pass
// timestamps. The slot's fence covers the command buffer and the host-visible buffers it uploaded, so
// the slot is safe to record again; skipping the device-wide idle keeps the CPU off the GPU's heels.
// A slot that was never submitted has a signalled fence, so the wait returns immediately.
fn (mut r Renderer) wait_for_frame_slot(slot int, what string) ! {
	frame := r.frames[slot]
	// Count the wait this frame owed even when its fence already signalled: tests assert the number of
	// wait points per frame, which must not depend on how far the GPU had got.
	r.frame_fence_waits++
	if r.device.fence_status(frame.in_flight) != .success {
		r.device.wait_for_fence(frame.in_flight, what) or { return err }
	}
	r.read_frame_queries(frame.recorder)
}

// submit_target_frame submits one recorded target frame. With wait false the submission stays in
// flight and the caller moves to another frame slot, so a fence wait covers it later instead of
// blocking this view.
fn (mut r Renderer) submit_target_frame(frame FrameSlot, label string, wait bool) ! {
	r.device.reset_fence(frame.in_flight)
	submit_result := r.device.submit_result(frame.cmd, frame.in_flight)
	if submit_result != .success {
		// The fence was reset above and may never signal; don't let the next frame wait on it.
		r.lost = true
		return error('vkQueueSubmit (${label}) failed: ${submit_result}')
	}
	r.frame_submits++
	if !wait {
		return
	}
	r.frame_fence_waits++
	r.device.wait_for_fence(frame.in_flight, label) or {
		r.lost = true
		return err
	}
}

// end_target_scene_view records the target's scene draws, ends the pass, submits the frame and
// returns the readback pixels when requested.
fn (mut r Renderer) end_target_scene_view(mut view View) ![]u8 {
	r.check_owner_thread()
	target := view.target
	defer {
		view.active = false
	}
	if !r.frame_active || !r.target_active {
		return error('end_view called without an active view')
	}
	if target.destroyed {
		r.frame_active = false
		r.target_active = false
		return error('end_view: render target was destroyed')
	}
	if !r.resources.valid(target.token(), .render_target) {
		r.frame_active = false
		r.target_active = false
		return error('end_view: render target handle is stale')
	}
	if target.width != r.offscreen_width || target.height != r.offscreen_height {
		r.frame_active = false
		r.target_active = false
		return error('end_view: render target size changed while recording')
	}
	mut frame := r.frames[r.frame_index]
	r.write_scene(view, mut frame)!
	record_started := time.now()
	r.record_draws(frame.cmd, mut frame, view, target.pipeline_cache, Pipeline{}, target.width,
		target.height) or {
		r.frame_active = false
		r.target_active = false
		return err
	}
	r.frame_stats.record_ns = u64(time.since(record_started).nanoseconds())
	r.frames[r.frame_index].recorder.end_pass()
	r.frames[r.frame_index].recorder.leave_attachments(PassImages{
		color: target.image
		depth: if target.depth_format != .undefined { target.depth_image } else { vulkan.Image(0) }
	}, .shader_read_only_optimal, .shader_read_only_optimal)
	r.gpu_pass_end()
	if r.batch_open {
		r.frame_active = false
		r.target_active = false
		if !view.readback {
			// One pass of a larger command buffer: recording continues and end_frame submits once.
			view.readback_pixels = []u8{}
			return []u8{}
		}
		return r.flush_batch_readback(mut view, target, true)!
	}
	r.frames[r.frame_index].recorder.frame_end_timestamp()
	r.frame_meter.record_cpu()
	r.frames[r.frame_index].recorder.finish('') or {
		r.frame_active = false
		r.target_active = false
		return err
	}
	r.frame_active = false
	r.target_active = false
	submit_started := time.now()
	// A view whose result a later pass samples as a texture does not need the CPU to wait: the queue
	// orders the next submission after this one. defer_wait hands the frame to the GPU and moves to
	// the next slot, so this submission stays in flight while the following view records; the slot's
	// fence is waited when the ring comes back to it. A readback needs the pixels now, so it always
	// waits, and defer_wait is ignored for it.
	deferred := view.defer_wait && !view.readback
	r.submit_target_frame(frame, 'render target', !deferred)!
	if !deferred {
		r.read_frame_queries(r.frames[r.frame_index].recorder)
	}
	r.frame_stats.render_submit_wait_ns = u64(time.since(submit_started).nanoseconds())
	// Readback is a separate submission so its queue/fence cost is not folded into the render wait.
	// A view that a later pass samples as a texture skips it entirely: the render submit above
	// already leaves the colour image in SHADER_READ_ONLY.
	if deferred {
		r.frame_index = (r.frame_index + 1) % r.frames.len
	}
	if view.readback {
		target.ensure_readback(r.device, r.allocator)!
		r.frames[r.frame_index].recorder.begin_commands(frame.cmd, 'readback')!
		r.frames[r.frame_index].recorder.record_target_readback(target)
		r.frames[r.frame_index].recorder.finish('readback')!
		readback_submit_started := time.now()
		r.submit_target_frame(frame, 'readback', true)!
		r.frame_stats.readback_submit_wait_ns = u64(time.since(readback_submit_started).nanoseconds())
	}
	if view.readback {
		r.copy_target_readback(mut view, target, true)
	} else {
		view.readback_pixels = []u8{}
	}
	r.frame_meter.record_gpu(r.last_gpu_ms)
	debug_log('end target ${target.width}x${target.height} readback=${view.readback}')
	return view.readback_pixels
}

// Readback for RGBA16F views: exposure EV100, ACES fitted tonemap, then explicit sRGB encoding.
// This is a CPU helper for tests and tools; the PBR window path does the same on the GPU. A non-HDR
// view returns its readback unchanged, a view with readback off returns an empty slice, and the CPU
// time lands in frame_stats.tonemap_cpu_ns.
pub fn (mut r Renderer) tonemap_pixels(view &View, ev100 f32) []u8 {
	pixels := view.readback_pixels
	if !view.hdr {
		return pixels
	}
	if pixels.len == 0 {
		return []u8{}
	}
	tonemap_started := time.now()
	tonemapped := tonemap_hdr_rgba8(pixels, view.width, view.height, ev100)
	r.frame_stats.tonemap_cpu_ns = u64(time.since(tonemap_started).nanoseconds())
	write_test_capture(tonemapped, int(view.width), int(view.height), r.frame_stats.draw_calls)
	return tonemapped
}

// Test-only seam: when NEOMYS_CAPTURE_PPM is set, keep the first non-black readback from a frame
// that recorded draw commands. Clear-only setup and fallback frames are skipped, while a flat test
// pattern that was actually drawn still leaves a visual artefact. The gallery harness points it at
// one file per test, so assertion tests do not change their normal behaviour.
fn write_test_capture(pixels []u8, width int, height int, draw_calls int) {
	path := os.getenv('NEOMYS_CAPTURE_PPM')
	if path == '' || draw_calls <= 0 || width <= 0 || height <= 0
		|| pixels.len < width * height * 4 {
		return
	}
	if os.exists(path) {
		return
	}
	mut has_colour := false
	for i := 0; i < width * height; i++ {
		if pixels[i * 4] != 0 || pixels[i * 4 + 1] != 0 || pixels[i * 4 + 2] != 0 {
			has_colour = true
			break
		}
	}
	if !has_colour {
		return
	}
	mut ppm := []u8{cap: 32 + width * height * 3}
	ppm << 'P6\n${width} ${height}\n255\n'.bytes()
	for i := 0; i < width * height; i++ {
		ppm << pixels[i * 4]
		ppm << pixels[i * 4 + 1]
		ppm << pixels[i * 4 + 2]
	}
	os.write_file_array(path, ppm) or {}
}

// A frame's colour attachment is copied here after its dynamic-rendering scope when a capture was
// requested. request_capture allocates this on first use; a resize only refreshes an existing buffer.
fn (mut r Renderer) create_capture_buffer() ! {
	if r.capture_buffer.handle != vulkan.Buffer(0) {
		if r.capture_width == r.width && r.capture_height == r.height {
			// A same-size swapchain recreation (an out-of-date present, say) happens after the copy
			// already ran: the buffer still holds that frame, so keep it and its ready flag instead of
			// turning a successful capture into "needs a recorded frame". The shape is compared, not
			// the byte count, so a 100x200 -> 200x100 resize still rebuilds it.
			return
		}
		r.capture_buffer.destroy(r.device)
	}
	r.capture_ready = false
	r.capture_width = r.width
	r.capture_height = r.height
	r.capture_buffer = r.create_readback_buffer(u64(r.width * r.height * 4),
		vulkan.buffer_usage_transfer_dst_bit)!
}

// notify_surface_lost marks the window surface as lost without touching Vulkan. The next window
// frame rebuilds the surface and swapchain before it acquires an image. Platforms call this when
// the native window is destroyed, such as when an Android activity is backgrounded.
pub fn (mut r Renderer) notify_surface_lost() {
	r.check_owner_thread()
	r.surface_lost = true
	debug_log('surface lost; rebuild pending')
}

// recover_surface creates a fresh window surface and swapchain after surface loss. It runs at the
// start of the next window frame; a failure leaves surface_lost set so a later frame retries.
fn (mut r Renderer) recover_surface() ! {
	if r.width == 0 || r.height == 0 {
		r.surface_lost = true
		return error('surface recovery needs a non-zero drawable')
	}
	r.rebuild_window_resources_impl(false, true) or {
		r.surface_lost = true
		return err
	}
	r.surface_lost = false
	debug_log('surface rebuilt · ${r.width}x${r.height} · present ${r.options.present_mode}')
}

// renew_window_surface destroys the old swapchain and surface and creates a new surface from the
// provider, then updates the renderer size from the provider. It runs after the window resources
// that referenced the old swapchain have been released.
fn (mut r Renderer) renew_window_surface() ! {
	surface := r.surface_ref or {
		return error('surface recovery: renderer has no Surface')
	}
	provider := r.surface_provider or {
		return error('surface recovery: renderer has no SurfaceProvider')
	}
	r.device.wait_idle()!
	surface.swapchain.destroy(r.device)
	unsafe {
		surface.swapchain = Swapchain{}
	}
	if surface.handle != vulkan.SurfaceKHR(0) {
		provider.destroy_surface(r.device.instance, surface.handle)
		unsafe {
			surface.handle = vulkan.SurfaceKHR(0)
		}
	}
	new_handle := provider.create_surface(r.device.instance)!
	unsafe {
		surface.handle = new_handle
		surface.destroyed = false
	}
	r.surface = new_handle
	width, height := provider.size()
	if width > 0 && height > 0 {
		r.width = width
		r.height = height
		unsafe {
			surface.width = width
			surface.height = height
		}
	}
}

// recreate_swapchain rebuilds the swapchain and every window resource that depends on its size or
// pass identity. It keeps the requested present mode, SSAO settings and materials alive. When the
// surface was marked lost, this also creates a new surface.
fn (mut r Renderer) recreate_swapchain() ! {
	if r.surface_lost {
		r.recover_surface()!
		return
	}
	r.rebuild_window_resources(false)!
}

// rebuild_window_resources rebuilds the swapchain and window resources, or only the HDR/PBR scene
// target, pipelines and SSAO pass when keep_swapchain is true. Keeping the swapchain alive on an
// MSAA change avoids the brief present-chain hiccup and window flash a swapchain replacement causes.
fn (mut r Renderer) rebuild_window_resources(keep_swapchain bool) ! {
	r.rebuild_window_resources_impl(keep_swapchain, false)!
}

// rebuild_window_resources_impl is rebuild_window_resources with an optional window-surface renewal.
// It saves the preferred swapchain format before renewing because the old swapchain is destroyed.
fn (mut r Renderer) rebuild_window_resources_impl(keep_swapchain bool, renew_surface bool) ! {
	if keep_swapchain {
		debug_log('target switch · rebuild scene target without recreating the swapchain')
	} else {
		debug_log('recreate · ${r.width}x${r.height} · present ${r.options.present_mode}')
	}
	if r.width == 0 || r.height == 0 {
		return
	}
	r.device.wait_idle()!
	r.device.clear_classic_framebuffers()
	// The swapchain passes are about to change identity; their pipeline sets go with them. Cached
	// target passes stay, so a resize does not rebuild an offscreen view's pipelines.
	r.destroy_pbr_pipelines_for(r.swapchain.pass)
	r.destroy_pbr_pipelines_for(r.window_scene.pass)
	// Keep the AO quality the application chose across the resize and across MSAA switches.
	// WindowSsao keeps its settings when destroyed, so a pass that was inactive at 1x/2x still
	// restores the application's taps and resolution when the count returns to 4x. A renderer
	// that never had a pass falls back to the creation defaults.
	ssao_settings := if r.ssao_window.settings.samples > 0 {
		r.ssao_window.settings
	} else {
		SsaoSettings{}
	}
	r.ssao_window.destroy(r.device)
	// The PBR scene targets belong to the frame slots, not to the swapchain. Release them before
	// creating the new swapchain so resize does not hold both sets at once.
	r.window_scene.destroy(r.device, r.descriptor_pool)
	r.window_scene = WindowScene{}
	r.legacy_soft.destroy(r.device, r.descriptor_pool)
	r.legacy_soft = SoftParticles{}
	r.window_attachments.destroy(r.device)
	r.window_attachments = WindowAttachments{}
	mut next_cache := PipelineCache{
		mobile: r.options.mobile
	}
	mut new_width := r.width
	mut new_height := r.height
	if keep_swapchain {
		samples := choose_sample_count(r.device, r.options.sample_count)
		r.swapchain.samples = samples
		r.swapchain.ssao_path = r.options.ssao && r.options.depth
			&& samples == vulkan.sample_count_4_bit
		r.sky_pipeline.destroy(r.device)
		r.pipeline_cache.destroy(r.device)
		r.world_pipeline_cache.destroy(r.device)
		r.pipelines_ready = false
		r.pipeline_cache = next_cache
	} else {
		prefer_format := r.swapchain.format
		prefer_color_space := r.swapchain.color_space
		mut old_swapchain := r.swapchain.handle
		if renew_surface {
			r.renew_window_surface()!
			old_swapchain = vulkan.SwapchainKHR(0)
		}
		next_pass := r.next_pass_identity()
		next := create_swapchain(r.device, r.surface, r.width, r.height, old_swapchain,
			prefer_format, prefer_color_space, r.options, next_pass)!
		if renew_surface {
			unsafe {
				surface := r.surface_ref or {
					next.destroy(r.device)
					return error('recreate_swapchain: renderer has no Surface')
				}
				surface.swapchain = next
				surface.width = next.extent.width
				surface.height = next.extent.height
			}
			r.width = next.extent.width
			r.height = next.extent.height
		}
		if !r.options.hdr && !r.options.pbr && r.options.precompile_pipelines {
			next_target := pipeline_target(next.pass, next.format,
				if r.options.depth { next.depth_format } else { vulkan.Format.undefined }, next.samples)
			precompile_pipelines(mut next_cache, r.device, next_target, r.descriptor_layout,
				r.scene_layout, legacy_world_pipeline_kinds()) or {
				next_cache.destroy(r.device)
				next.destroy(r.device)
				return err
			}
		}
		r.sky_pipeline.destroy(r.device)
		r.pipeline_cache.destroy(r.device)
		r.world_pipeline_cache.destroy(r.device)
		r.pipelines_ready = false
		if !renew_surface {
			surface := r.surface_ref or {
				next.destroy(r.device)
				return error('recreate_swapchain: renderer has no Surface')
			}
			dev := r.device_ref or {
				next.destroy(r.device)
				return error('recreate_swapchain: renderer has no Device')
			}
			dev.replace_surface_swapchain(surface, next)
		}
		r.depth_format = r.swapchain.depth_format
		if !r.options.hdr {
			r.window_attachments = create_window_attachments(r.device, r.swapchain, r.frames.len,
				r.options.depth)!
		}
		if actual := present_mode_from_vulkan(r.swapchain.present_mode) {
			r.options.present_mode = actual
		}
		r.pipeline_cache = next_cache
		new_width = next.extent.width
		new_height = next.extent.height
	}
	if r.options.hdr {
		pass := r.next_pass_identity()
		overlay_pass := r.next_pass_identity()
		r.window_scene = create_window_scene(r.device, r.swapchain, r.descriptor_pool,
			r.descriptor_layout, r.scene_layout, r.frames.len, r.swapchain.samples,
			r.options.render_scale, pass, overlay_pass, r.postfx_shader)!
		r.world_pass = r.window_scene.pass
		r.world_samples = r.window_scene.samples
	} else {
		r.world_pass = r.swapchain.pass
		r.world_samples = r.swapchain.samples
	}
	if r.options.precompile_pipelines {
		world_target := pipeline_target(r.world_pass,
			if r.options.hdr { vulkan.Format.r16_g16_b16_a16_sfloat } else { r.swapchain.format },
			if r.options.depth { r.depth_format } else { vulkan.Format.undefined }, r.world_samples)
		r.sky_pipeline = create_sky_pipeline(r.device, world_target, r.scene_layout)!
		r.precompile_world_pipelines(world_target)!
		r.pipelines_ready = true
	}
	if r.options.hdr {
		r.rebuild_window_tonemap_sets([])!
	}
	if r.swapchain.ssao_path {
		ao_pass := r.next_pass_identity()
		if r.options.hdr {
			r.ssao_window = create_window_ssao_hdr(r, ao_pass, ssao_settings)!
			if !r.options.pbr {
				r.rebuild_window_tonemap_sets(r.ssao_window.ao_textures)!
			}
		} else {
			composite_pass := r.next_pass_identity()
			r.ssao_window = create_window_ssao(r, r.swapchain, ao_pass, composite_pass,
				ssao_settings)!
		}
		if r.options.ssao {
			debug_log('SSAO active · ${if r.ssao_window.settings.full_resolution {
				'full resolution'
			} else {
				'half resolution'
			}} · ${r.ssao_window.settings.samples} taps')
		}
	} else if r.options.ssao {
		debug_log('SSAO suspended · needs 4x MSAA · running at ${r.window_samples()}x')
	}
	r.update_scene_ao_bindings()
	r.width = new_width
	r.height = new_height
	r.caps = build_caps(r.device, r.swapchain)
	// Keep an already allocated capture buffer in step with the window shape. Do not allocate one
	// for a resize alone: a renderer that never captures must not gain a full-size readback buffer.
	if r.capture_buffer.handle != vulkan.Buffer(0) {
		r.create_capture_buffer()!
	}
}

// Changes the frame-rate cap used by begin_view. Zero removes the cap. Pacing sleeps between frames,
// so it smooths frame time without changing how fast a frame is recorded.
pub fn (mut r Renderer) set_target_fps(fps u32) {
	r.check_owner_thread()
	r.options.target_fps = fps
}

// The frame-rate cap currently in effect; 0 means begin_view does not pace.
pub fn (r &Renderer) target_fps() u32 {
	return r.options.target_fps
}

// The wall-clock pause the bundled examples put after each presented frame to keep a demo near 60 FPS.
// NEOMYS_FRAME_DELAY_MS overrides it, and 0 removes the pause, so a performance run can time the render
// loop instead of the demo pacing. Unset, the pause is 16 ms.
pub fn example_frame_delay() time.Duration {
	value := os.getenv('NEOMYS_FRAME_DELAY_MS')
	if value == '' {
		return 16 * time.millisecond
	}
	mut milliseconds := value.int()
	if milliseconds < 0 {
		milliseconds = 0
	}
	return time.Duration(milliseconds) * time.millisecond
}

// An opt-in for performance harnesses: NEOMYS_PRESENT_MODE=fifo|mailbox|immediate overrides the
// present mode a windowed renderer asks for, so a benchmark can time frames without the display's
// vsync cap. Unset leaves the caller's options alone, and a surface that lacks the requested mode
// still falls back to FIFO like any other request.
fn present_mode_override() ?PresentMode {
	requested := os.getenv('NEOMYS_PRESENT_MODE').trim_space().to_lower()
	return match requested {
		'fifo' { PresentMode.fifo }
		'mailbox' { PresentMode.mailbox }
		'immediate' { PresentMode.immediate }
		else { none }
	}
}

// The present mode currently in effect. When the surface does not offer the requested mode the
// swapchain uses FIFO, and this reports FIFO.
pub fn (r &Renderer) present_mode() PresentMode {
	return r.options.present_mode
}

// The effective multisample count for the 3D scene target (PBR window mode) or
// the swapchain (legacy window mode). Headless renderers report 1.
// has_swapchain reports whether this renderer borrowed a window swapchain. A headless renderer has
// no swapchain, so window-only methods must check this before touching the pointer.
fn (r &Renderer) has_swapchain() bool {
	return r.swapchain != unsafe { nil } && r.swapchain.handle != vulkan.SwapchainKHR(0)
}

// window_samples reports the effective MSAA count for the HDR scene target or the legacy swapchain.
// A headless renderer reports 1 because it has no window attachments.
pub fn (r &Renderer) window_samples() u32 {
	if !r.has_swapchain() {
		return 1
	}
	if r.options.hdr {
		return r.window_scene.samples
	}
	return r.swapchain.samples
}

// Switches presentation at runtime, for a settings menu's vsync toggle. This recreates the swapchain,
// so it waits for the GPU and invalidates custom pipelines built for the old target/pass identity.
pub fn (mut r Renderer) set_present_mode(mode PresentMode) ! {
	r.check_owner_thread()
	if !r.has_swapchain() {
		return error('set_present_mode needs a window renderer')
	}
	if mode !in r.caps.present_modes {
		return error('present mode ${mode} is not supported by this surface')
	}
	if r.options.present_mode == mode {
		return
	}
	r.options.present_mode = mode
	r.recreate_swapchain()!
}

// Switches MSAA at runtime, for a settings menu's sample count toggle. The requested count is
// clamped to the highest supported count at or below it, and an unchanged effective count is a
// no-op. The HDR window path keeps the swapchain alive and rebuilds only the window scene,
// pipelines, tonemap bindings and SSAO pass, so an MSAA switch does not flash the present chain.
// The legacy and direct-LDR swapchain paths still recreate the swapchain because their pass
// attachments own the sample count.
pub fn (mut r Renderer) set_sample_count(samples u32) ! {
	r.check_owner_thread()
	if !r.has_swapchain() {
		return error('set_sample_count needs a window renderer')
	}
	effective := choose_sample_count(r.device, samples)
	if effective == r.window_samples() {
		r.options.sample_count = effective
		return
	}
	r.check_not_recording('set_sample_count')!
	debug_log('MSAA ${r.window_samples()}x -> ${effective}x')
	r.options.sample_count = effective
	if r.options.hdr {
		r.rebuild_window_resources(true)!
	} else {
		r.recreate_swapchain()!
	}
}

// set_low_shading switches standard PBR materials between the full shading model and the cheap
// Lambert + Blinn-Phong LOW response on the next recorded frame. Custom material shaders ignore it.
pub fn (mut r Renderer) set_low_shading(enabled bool) {
	r.check_owner_thread()
	r.low_shading = enabled
}

// low_shading_enabled reports whether the cheap PBR shading path is active.
pub fn (r &Renderer) low_shading_enabled() bool {
	return r.low_shading
}

// mobile_shading_enabled reports whether the mobile GPU shader profile is active.
pub fn (r &Renderer) mobile_shading_enabled() bool {
	return r.options.mobile
}

// set_render_scale scales the HDR/PBR window scene target at runtime for a quality menu. Values
// must be in (0, 1]; a lower scale rebuilds the scene target without recreating the swapchain. The
// 2D overlay stays at full swapchain resolution.
pub fn (mut r Renderer) set_render_scale(scale f32) ! {
	r.check_owner_thread()
	if r.destroyed {
		return error('set_render_scale called after destroy')
	}
	if !(scale > 0.0 && scale <= 1.0) {
		return error('render_scale must be in (0, 1]')
	}
	if !r.has_swapchain() {
		return error('set_render_scale needs a window renderer')
	}
	if scale < 1.0 && !r.options.hdr && !r.options.pbr {
		return error('render_scale below 1.0 requires hdr: true or pbr: true')
	}
	if scale < 1.0 && r.options.ssao {
		return error('render_scale below 1.0 cannot be combined with ssao: true')
	}
	if scale < 1.0 && r.options.pbr_ldr {
		return error('render_scale below 1.0 needs the HDR scene target, not pbr_ldr')
	}
	if r.options.render_scale == scale {
		return
	}
	r.check_not_recording('set_render_scale')!
	r.options.render_scale = scale
	if r.options.hdr {
		r.rebuild_window_resources(true)!
	}
}

// set_content_rect limits the HDR window resolve and 2D overlay to a rectangle inside the
// swapchain, in pixels from the top-left corner. The rest of the swapchain is cleared black, which
// lets a mobile build present a centered window without resizing the native surface. Width or
// height of zero restores the full swapchain. The rectangle applies to the next recorded frame;
// the 2D camera fit and input mapping are the caller's responsibility (gfx.Draw.set_content_rect
// does both).
pub fn (mut r Renderer) set_content_rect(x u32, y u32, width u32, height u32) ! {
	r.check_owner_thread()
	if r.destroyed {
		return error('set_content_rect called after destroy')
	}
	if !r.has_swapchain() {
		return error('set_content_rect needs a window renderer')
	}
	if width == 0 || height == 0 {
		r.content_rect_x = 0
		r.content_rect_y = 0
		r.content_rect_w = 0
		r.content_rect_h = 0
		return
	}
	if x >= r.swapchain.extent.width || y >= r.swapchain.extent.height
		|| x + width > r.swapchain.extent.width || y + height > r.swapchain.extent.height {
		return error('content rect ${x},${y} ${width}x${height} is outside the ${r.swapchain.extent.width}x${r.swapchain.extent.height} swapchain')
	}
	r.check_not_recording('set_content_rect')!
	r.content_rect_x = x
	r.content_rect_y = y
	r.content_rect_w = width
	r.content_rect_h = height
}

// content_rect returns the active presentation rectangle in pixels. A full-swapchain or headless
// renderer returns 0, 0, 0, 0.
pub fn (r &Renderer) content_rect() (u32, u32, u32, u32) {
	if !r.has_swapchain() || r.content_rect_w == 0 || r.content_rect_h == 0 {
		return 0, 0, 0, 0
	}
	return r.content_rect_x, r.content_rect_y, r.content_rect_w, r.content_rect_h
}

// resize changes the window renderer's size and recreates the swapchain and dependent attachments. A
// zero size or the current size is a no-op.
pub fn (mut r Renderer) resize(width u32, height u32) ! {
	r.check_owner_thread()
	if r.swapchain == unsafe { nil } {
		return error('resize needs a window renderer')
	}
	if width == 0 || height == 0 {
		return
	}
	r.check_not_recording('resize')!
	if width == r.width && height == r.height {
		return
	}
	debug_log('resize ${width}x${height}')
	r.width = width
	r.height = height
	r.recreate_swapchain()!
}

// frame_submit_count reports how many graphics frame submissions the renderer has made.
pub fn (r &Renderer) frame_submit_count() u64 {
	return r.frame_submits
}

// frame_wait_count reports how many fence waits the renderer performed. A frame-slot wait counts even
// when its fence was already signalled: it is the wait the frame owed, not the time the CPU blocked.
pub fn (r &Renderer) frame_wait_count() u64 {
	return r.frame_fence_waits
}

// exposure returns the EV100 value currently applied by the HDR tonemap.
pub fn (r &Renderer) exposure() f32 {
	return r.exposure_ev100
}

// set_exposure changes the EV100 exposure used by the HDR tonemap. The new value applies to the next
// recorded window frame.
pub fn (mut r Renderer) set_exposure(ev100 f32) {
	r.check_owner_thread()
	r.exposure_ev100 = ev100
}

// scene_ao_texture is the AO image the PBR shader samples for this frame slot, or the white
// fallback when the pass is off.
fn (r &Renderer) scene_ao_texture(frame_i int) &Texture {
	if r.ssao_window.active && r.ssao_window.hdr && frame_i < r.ssao_window.ao_textures.len {
		return &r.ssao_window.ao_textures[frame_i]
	}
	return &r.white
}

// update_scene_ao_bindings points every scene descriptor's binding 2 at its frame slot's AO image.
// Call it after the SSAO images are created or recreated, before the next frame.
fn (mut r Renderer) update_scene_ao_bindings() {
	for frame_i, frame in r.frames {
		texture := r.scene_ao_texture(frame_i)
		for slot in frame.scenes {
			write_scene_ao(r.device, slot.descriptor, texture)
		}
	}
}

// grow_scene_lights replaces one slot's SceneLights buffer with a larger one and rebinds the scene
// descriptor. The old buffer is retired until the GPU is idle.
fn (mut r Renderer) grow_scene_lights(mut slot SceneSlot, needed int) ! {
	next := grow_capacity(slot.light_capacity, needed)
	mut replacement := r.device.create_host_buffer_with_allocator(r.frame_allocator(),
		scene_light_buffer_bytes(next), vulkan.buffer_usage_storage_buffer_bit)!
	write_scene_lights(r.device, slot.descriptor, replacement.handle, next)
	mut old := slot.lights
	r.defer_buffer(mut old)
	slot.lights = replacement
	slot.light_capacity = next
}

// grow_scene_tiles replaces one slot's tile storage buffer with a larger one and rebinds the scene
// descriptor. The old buffer is retired until the GPU is idle.
fn (mut r Renderer) grow_scene_tiles(mut slot SceneSlot, total_words int) ! {
	next := grow_capacity(slot.tile_capacity, total_words)
	mut replacement := r.device.create_host_buffer_with_allocator(r.frame_allocator(),
		light_tile_buffer_bytes(next), vulkan.buffer_usage_storage_buffer_bit)!
	write_scene_tiles(r.device, slot.descriptor, replacement.handle, next)
	mut old := slot.tiles
	r.defer_buffer(mut old)
	slot.tiles = replacement
	slot.tile_capacity = next
}

// write_scene copies this view's packed scene state into the frame's mapped scene buffers. The
// SceneLights storage buffer grows when the view has more lights than the slot's current capacity.
// It also clears stale environment terms when the view names an environment that no longer exists.
fn (mut r Renderer) write_scene(view &View, mut frame FrameSlot) ! {
	idx := frame.active_scene
	if frame.scenes.len == 0 || idx < 0 || idx >= frame.scenes.len
		|| frame.scenes[idx].buffer.mapped == unsafe { nil } {
		return
	}
	fast_light, fast_intensity := pbr_fast_directional_light(view)
	r.pbr_fast_light = fast_light
	mut slot := frame.scenes[idx]
	needed := view.lights.len
	if needed > slot.light_capacity {
		r.grow_scene_lights(mut slot, needed)!
		frame.scenes[idx] = slot
	}
	needed_floats := needed * 20
	if r.scene_light_scratch.len < needed_floats {
		r.scene_light_scratch = []f32{len: needed_floats}
	}
	for i, light in view.lights {
		base := i * 20
		kind := f32(int(light.kind))
		range := if light.kind == .directional { f32(0) } else { light.range }
		direction := normalize3(light.direction)
		inner, outer := light_spot_cosines(light)
		r.scene_light_scratch[base] = light.position[0]
		r.scene_light_scratch[base + 1] = light.position[1]
		r.scene_light_scratch[base + 2] = light.position[2]
		r.scene_light_scratch[base + 3] = range
		r.scene_light_scratch[base + 4] = direction[0]
		r.scene_light_scratch[base + 5] = direction[1]
		r.scene_light_scratch[base + 6] = direction[2]
		r.scene_light_scratch[base + 7] = kind
		r.scene_light_scratch[base + 8] = light.color[0]
		r.scene_light_scratch[base + 9] = light.color[1]
		r.scene_light_scratch[base + 10] = light.color[2]
		r.scene_light_scratch[base + 11] = light_intensity(light)
		r.scene_light_scratch[base + 12] = inner
		r.scene_light_scratch[base + 13] = outer
		r.scene_light_scratch[base + 14] = if light.casts_shadow { f32(1) } else { f32(0) }
		r.scene_light_scratch[base + 15] = if light.units == .candela { f32(1) } else { f32(0) }
		shadow_tile := if i < view.light_shadows.len {
			view.light_shadows[i]
		} else {
			[f32(0), 0, 0, 0]!
		}
		r.scene_light_scratch[base + 16] = shadow_tile[0]
		r.scene_light_scratch[base + 17] = shadow_tile[1]
		r.scene_light_scratch[base + 18] = shadow_tile[2]
		r.scene_light_scratch[base + 19] = shadow_tile[3]
	}
	if needed_floats > 0 && slot.lights.mapped != unsafe { nil } {
		unsafe {
			vmemcpy(slot.lights.mapped, &r.scene_light_scratch[0], needed_floats * int(sizeof(f32)))
		}
	}
	mut scene := view.scene
	if fast_light {
		// Keep the legacy first-light fields in sync with the single directional light even when it
		// was attached after view creation, because the lean shader reads them directly.
		light := view.lights[0]
		scene.light_dir = [light.direction[0], light.direction[1], light.direction[2], 0.0]!
		scene.light_color = [light.color[0], light.color[1], light.color[2], 1.0]!
	}
	// The packed light buffer is authoritative: keep the shader loop count in sync with what was
	// actually written, even for a view whose light list was replaced or copied. z carries the
	// effective intensity for the lean PBR shader when the view takes the single-light path.
	scene.light_count = [f32(needed), 0, if fast_light { fast_intensity } else { f32(0.0) }, 0]!
	if r.ssao_window.active && r.ssao_window.hdr {
		// The PBR shader samples the AO image for the IBL term only.
		scene.scene_params[3] = 1.0
	}
	if view.environment_id != 0 && view.environment_id !in r.environments {
		// The environment this view named was destroyed after the view was configured. Its descriptor
		// resolves to the black fallback, so drop the stale SH9 terms too: the fallback must not keep
		// lighting the scene through data the view no longer samples.
		scene.environment_params = [f32(0), 0, 0, 0]!
		for i in 0 .. 9 {
			scene.irradiance_sh[i] = [f32(0), 0, 0, 0]!
		}
	}
	// Direct-LDR window frames use the built-in PBR shader's output tonemap. Target views and the
	// HDR window path keep linear output for their scene targets and tonemap pass.
	ldr_output := r.options.pbr_ldr && view.kind == .window
	scene.output_params = [r.exposure_ev100, if ldr_output { f32(1) } else { f32(0) },
		if r.low_shading { f32(1) } else { f32(0) }, 0]!
	unsafe {
		vmemcpy(slot.buffer.mapped, &scene, int(sizeof(SceneData)))
	}
}

// begin_window_view acquires a swapchain image, selects the scene attachments and starts the scene
// pass. It returns false for a skipped frame after an out-of-date swapchain or an acquire timeout.
fn (mut r Renderer) begin_window_view(mut view View) !bool {
	r.check_owner_thread()
	if r.lost {
		return error('begin_view called after device loss')
	}
	if r.frame_active {
		return error('begin_view called while a frame is active')
	}
	if r.batch_open && r.batch_present {
		return error('begin_view: a frame batch records one window view')
	}
	// Recover before has_swapchain: a failed recovery can leave the old swapchain gone while the
	// native window is not ready, and the next frame must retry rather than report a headless renderer.
	if r.surface_lost {
		r.recover_surface() or {
			debug_log('surface recovery not ready; retrying next frame: ${err}')
			return false
		}
	}
	if !r.has_swapchain() {
		return error('begin_view needs a window renderer; use create_target_view')
	}
	trace_log('begin window frame ${r.frame_index} target_fps=${r.options.target_fps}')
	r.create_world_pipelines()!
	if !r.batch_open {
		// A frame batch paced the frame when it opened.
		r.wait_for_target_fps()
	}
	view.kind = .window
	view.active = false
	view.readback_pixels = []u8{}
	view.width = r.width
	view.height = r.height
	view.samples = r.window_samples()
	view.scope = window_pass_scope(r.options.hdr, r.options.pbr, r.options.pbr_ldr)
	view.refresh_sky_aspect()
	view.target = unsafe { nil }
	view.target_id = 0
	r.next_scene_slot(r.frame_index)!
	r.begin_view_regions(r.frame_index)
	mut frame := r.frames[r.frame_index]
	if r.batch_open {
		// The batch waited this slot and opened the command buffer; the window pass appends to it.
		if r.frame_index != r.batch_slot {
			return error('begin_view: the frame batch is recording into another slot')
		}
		r.batch_dirty = true
	} else {
		r.wait_for_frame_slot(r.frame_index, 'the previous frame')!
		r.flush_deferred_buffers()!
	}
	if r.fake_acquire_out_of_date {
		r.fake_acquire_out_of_date = false
		r.acquire_recoveries++
		debug_log('acquire out of date; rebuilding')
		r.recreate_swapchain() or {
			r.surface_lost = true
			debug_log('swapchain rebuild failed: ${err}; surface recovery pending')
			return false
		}
		return false
	}
	mut image_index := u32(0)
	acquired := vulkan.acquire_next_image_khr(r.device.handle, r.swapchain.handle,
		gpu_wait_timeout_ns,
		frame.image_available, vulkan.Fence(0), &image_index)
	if acquired == .error_surface_lost_khr {
		r.surface_lost = true
		debug_log('surface lost while acquiring; rebuilding next frame')
		return false
	}
	if acquired == .error_out_of_date_khr {
		r.acquire_recoveries++
		debug_log('acquire out of date; rebuilding')
		r.recreate_swapchain() or {
			r.surface_lost = true
			debug_log('swapchain rebuild failed: ${err}; surface recovery pending')
			return false
		}
		return false
	}
	if acquired == .timeout {
		return false
	}
	if acquired != .success && acquired != .suboptimal_khr {
		return error('vkAcquireNextImageKHR failed: ${acquired}')
	}

	if !r.batch_open {
		r.frames[r.frame_index].recorder.begin(frame.cmd, frame.query_pool, '')!
	}

	r.image_index = image_index
	// The HDR PBR path defers its scene pass to end_window_view: it records a current-frame PBR
	// depth prepass and the AO pass first, then opens the scene pass. The non-PBR HDR path records
	// its AO pass after the scene, so the tonemap samples current-frame AO.
	if r.options.pbr {
		// The window pass's PBR pipelines are built by its first PBR draw, not here. Direct-LDR
		// PBR targets the swapchain format; the HDR path targets its RGBA16F scene image.
		pbr_format := if r.options.hdr {
			vulkan.Format.r16_g16_b16_a16_sfloat
		} else {
			r.swapchain.format
		}
		r.activate_pbr_pass(pipeline_target(r.world_pass, pbr_format, r.swapchain.depth_format,
			r.world_samples))
	}
	defer_scene := r.ssao_window.active && r.options.hdr && r.options.pbr
	if !defer_scene {
		r.begin_window_scene_pass(mut view)!
	}
	r.batch.begin(r.white.descriptor)
	r.reset_draw_lists()
	r.write_scene(view, mut frame)!
	r.frame_stats = FrameStats{}
	r.sky_pending = false
	r.active_descriptor = r.white.descriptor
	r.active_custom_pass = r.world_pass
	r.frame_active = true
	view.active = true
	if !r.batch_open {
		r.frame_meter.begin()
	}
	return true
}

// begin_window_scene_pass opens the window scene pass with the current frame slot's HDR or legacy
// attachments. The HDR PBR AO path calls it from end_window_view after its depth prepass and AO
// pass; every other path calls it from begin_window_view.
fn (mut r Renderer) begin_window_scene_pass(mut view View) ! {
	extent := if r.options.hdr {
		vulkan.Extent2D{
			width:  r.window_scene.width
			height: r.window_scene.height
		}
	} else {
		r.swapchain.extent
	}
	image_i := int(r.image_index)
	// PBR scene targets and legacy window attachments belong to the frame slot, not the acquired
	// swapchain image. The slot's fence is waited before the slot is reused, so two in-flight
	// frames never share a target.
	scene_i := r.frame_index
	attachment_i := r.window_attachments.attachment_index(r.frame_index, image_i)
	// view.samples is window_samples(): the PBR scene's sample count or the swapchain's.
	color_view := if r.options.hdr {
		r.window_scene.views[scene_i]
	} else if view.samples > 1 {
		r.window_attachments.msaa_views[attachment_i]
	} else {
		r.swapchain.views[image_i]
	}
	resolve_view := if r.options.hdr {
		if view.samples > 1 { r.window_scene.resolve_views[scene_i] } else { vulkan.ImageView(0) }
	} else if view.samples > 1 {
		r.swapchain.views[image_i]
	} else {
		vulkan.ImageView(0)
	}
	depth_view := if !r.options.depth {
		vulkan.ImageView(0)
	} else if r.options.hdr {
		r.window_scene.depth_views[scene_i]
	} else {
		r.window_attachments.depth_views[attachment_i]
	}
	color_image := if r.options.hdr {
		if view.samples > 1 {
			r.window_scene.resolve_images[scene_i]
		} else {
			r.window_scene.images[scene_i]
		}
	} else {
		r.swapchain.images[image_i]
	}
	msaa_image := if r.options.hdr {
		if view.samples > 1 { r.window_scene.images[scene_i] } else { vulkan.Image(0) }
	} else if view.samples > 1 {
		r.window_attachments.msaa_images[attachment_i]
	} else {
		vulkan.Image(0)
	}
	depth_image := if !r.options.depth {
		vulkan.Image(0)
	} else if r.options.hdr {
		r.window_scene.depth_images[scene_i]
	} else {
		r.window_attachments.depth_images[attachment_i]
	}
	r.frames[r.frame_index].recorder.enter_attachments(PassImages{
		color:       color_image
		color_from:  .undefined
		multisample: msaa_image
		depth:       if r.options.depth { depth_image } else { vulkan.Image(0) }
		depth_from:  if r.ssao_window.active && r.options.hdr && r.options.pbr {
			.shader_read_only_optimal
		} else {
			.undefined
		}
	})
	scene_color_format := if r.options.hdr {
		vulkan.Format.r16_g16_b16_a16_sfloat
	} else {
		r.swapchain.format
	}
	scene_samples := r.window_samples()
	attachments := DynamicAttachments{
		color_view:     color_view
		color_layout:   .color_attachment_optimal
		resolve_view:   resolve_view
		depth_view:     depth_view
		depth_layout:   .depth_stencil_attachment_optimal
		color_format:   scene_color_format
		resolve_format: if resolve_view != vulkan.ImageView(0) {
			scene_color_format
		} else {
			vulkan.Format.undefined
		}
		depth_format:   if r.options.depth {
			r.swapchain.depth_format
		} else {
			vulkan.Format.undefined
		}
		color_samples:  scene_samples
		depth_samples:  scene_samples
		area:           vulkan.Rect2D{
			offset: vulkan.Offset2D{}
			extent: extent
		}
		// Direct-LDR writes sRGB-encoded values into the swapchain, so the clear colour must go
		// through the same exposure, ACES and sRGB path as the scene fragments. The HDR and legacy
		// paths clear their target with the linear view colour and tonemap later or not at all.
		clear_color:    if r.options.pbr_ldr {
			ldr_clear_color(view.clear, r.exposure_ev100)
		} else {
			view.clear
		}
		clear_depth:    1.0
		has_resolve:    resolve_view != vulkan.ImageView(0)
		has_depth:      r.options.depth
	}
	r.gpu_pass_begin('scene')
	r.frames[r.frame_index].recorder.begin_pass(attachments)!
}

// record_mesh_draws binds one pipeline and records each queued mesh draw with its descriptor,
// model-view-projection push constant and index range. It avoids a pipeline or descriptor rebind when
// many meshes share the same state.
fn record_mesh_draws(cmd vulkan.CommandBuffer, draws []MeshDraw, pipeline Pipeline) {
	vulkan.cmd_bind_pipeline(cmd, .graphics, pipeline.handle)
	for draw in draws {
		matrix := draw.mvp
		set := draw.descriptor
		vulkan.cmd_bind_descriptor_sets(cmd, .graphics, pipeline.layout, 0, 1, &set, 0,
			unsafe { nil })
		vulkan.cmd_push_constants(cmd, pipeline.layout, vulkan.shader_stage_vertex_bit, 0,
			u32(sizeof(Mat4)), unsafe { voidptr(&matrix[0][0]) })
		vulkan.cmd_draw_indexed(cmd, draw.index_count, 1, draw.first_index, i32(draw.vertex_base),
			0)
	}
}

// record_transparent_draws records the sorted transparent list. Each draw picks the pipeline for its
// blend mode, so alpha, additive, multiply and screen draws can interleave in depth order. The
// pipeline is rebound only when the mode changes.
fn (mut r Renderer) record_transparent_draws(cmd vulkan.CommandBuffer, draws []MeshDraw,
	pipelines PipelineCache) {
	mut bound := Pipeline{}
	for draw in draws {
		pipeline := pipelines.get(.transparent, draw.blend)
		if pipeline.handle == vulkan.Pipeline(0) {
			continue
		}
		if pipeline.handle != bound.handle {
			vulkan.cmd_bind_pipeline(cmd, .graphics, pipeline.handle)
			r.frame_stats.pipeline_binds++
			bound = pipeline
		}
		matrix := draw.mvp
		set := draw.descriptor
		vulkan.cmd_bind_descriptor_sets(cmd, .graphics, pipeline.layout, 0, 1, &set, 0,
			unsafe { nil })
		vulkan.cmd_push_constants(cmd, pipeline.layout, vulkan.shader_stage_vertex_bit, 0,
			u32(sizeof(Mat4)), unsafe { voidptr(&matrix[0][0]) })
		vulkan.cmd_draw_indexed(cmd, draw.index_count, 1, draw.first_index, i32(draw.vertex_base),
			0)
	}
}

// Lit pipelines take three descriptor sets: the texture, the per-frame scene data and the shadow map.
// The scene and shadow sets are constant for the whole batch, so they are bound once and each draw
// only rebinds the texture when it actually changes. This removes two binds per draw, which is a
// measurable share of CPU recording time in scenes with many individual objects.
fn bind_lit_scene_sets(cmd vulkan.CommandBuffer, layout vulkan.PipelineLayout,
	scene vulkan.DescriptorSet, shadow vulkan.DescriptorSet) {
	sets := [scene, shadow]
	vulkan.cmd_bind_descriptor_sets(cmd, .graphics, layout, 1, 2, unsafe { &sets[0] }, 0,
		unsafe { nil })
}

// bind_lit_texture binds the lit pipeline's texture descriptor set. Lit draw paths call it only when
// the texture actually changes.
fn bind_lit_texture(cmd vulkan.CommandBuffer, layout vulkan.PipelineLayout,
	descriptor vulkan.DescriptorSet) {
	vulkan.cmd_bind_descriptor_sets(cmd, .graphics, layout, 0, 1, &descriptor, 0, unsafe { nil })
}

// Binds the frame's shared vertex/index upload. Every block that reads it calls this itself - mesh,
// instanced and transparent draws - because the blocks between them bind their own meshes (PBR,
// cached, GPU-instanced, indirect, lit, custom). No ambient bind at the top: that is what let a legacy
// draw inherit a PBR mesh's buffers.
fn bind_frame_geometry(cmd vulkan.CommandBuffer, frame FrameSlot) {
	mut vertex_buffer := frame.vertex_buffer.handle
	offset := frame.vertex_byte_offset()
	vulkan.cmd_bind_vertex_buffers(cmd, 0, 1, &vertex_buffer, &offset)
	vulkan.cmd_bind_index_buffer(cmd, frame.index_buffer.handle, frame.index_byte_offset(), .uint32)
}

// grow_capacity is the smallest power-of-two multiple of current that holds needed, so a buffer that
// keeps hitting a new high water mark is resized O(log n) times instead of once per frame.
fn grow_capacity(current int, needed int) int {
	mut value := if current > 0 { current } else { 1 }
	for value < needed {
		value *= 2
	}
	return value
}

// ensure_geometry_capacity grows the per-frame upload buffers to hold one frame's geometry. It is the
// only growth point: it runs before the frame binds or uploads anything, because replacing the buffers
// discards their contents. Old buffers go through the retire queue instead of being destroyed here -
// a submitted frame may still be reading them - and the next begin_view frees them once the queue is
// idle. A growth replaces every slot's buffer set, so a Frame read before the call is stale: read the
// slot from Renderer.frames after it, as prepare_frame_draws does.
fn (mut r Renderer) ensure_geometry_capacity(vertices int, indices int, instances int) !bool {
	if vertices <= r.geometry.vertices && indices <= r.geometry.indices
		&& instances <= r.geometry.instances {
		return false
	}
	next := GeometryCapacity{
		vertices:  grow_capacity(r.geometry.vertices, vertices)
		indices:   grow_capacity(r.geometry.indices, indices)
		instances: grow_capacity(r.geometry.instances, instances)
	}
	largest := geometry_buffer_max_bytes(next)
	budget := device_memory_budget_bytes(r.device)
	if budget > 0 && largest > budget {
		return error('frame geometry needs a ${largest}-byte buffer; the device has ${budget} bytes of memory in total')
	}
	r.resize_frame_geometry(next)!
	r.geometry = next
	return true
}

// frame_allocator is the Device allocator that owns frame-slot upload buffers. The renderer's own
// allocator still owns its textures, staging and other resources.
fn (r &Renderer) frame_allocator() voidptr {
	if device := r.device_ref {
		return device.allocator
	}
	return r.allocator
}

// resize_frame_geometry allocates replacement geometry buffers for every frame slot before retiring
// the old ones, so a failed allocation leaves the renderer unchanged.
fn (mut r Renderer) resize_frame_geometry(caps GeometryCapacity) ! {
	mut replacements := []FrameGeometry{cap: r.frames.len}
	mut ok := false
	defer {
		if !ok {
			for replacement in replacements {
				replacement.destroy(r.device)
			}
		}
	}
	// Allocate every frame's new set before retiring a single old one, so a failed allocation leaves the
	// renderer exactly as it was.
	for _ in r.frames {
		replacements << create_frame_geometry(r.device, r.frame_allocator(), caps)!
	}
	ok = true
	for i in 0 .. r.frames.len {
		mut frame := r.frames[i]
		r.retire_frame_geometry(mut frame)
		replacements[i].install(mut frame)
		r.frames[i] = frame
	}
}

// retire_frame_geometry queues a frame's old geometry buffers for deferred destruction. Submitted work
// may still read them until the retire queue drains.
fn (mut r Renderer) retire_frame_geometry(mut frame FrameSlot) {
	mut vertex := frame.vertex_buffer
	mut index := frame.index_buffer
	mut instance := frame.instance_buffer
	mut sprite := frame.sprite_buffer
	mut indirect := frame.indirect_buffer
	r.defer_buffer(mut vertex)
	r.defer_buffer(mut index)
	r.defer_buffer(mut instance)
	r.defer_buffer(mut sprite)
	r.defer_buffer(mut indirect)
}

// prepare_frame_draws grows the upload buffers when this frame needs more, then uploads its geometry.
// It reads the slot after the growth and returns it: a resize installs new buffer handles in every
// slot, so a Frame copied before the call is stale by definition.
fn (mut r Renderer) prepare_frame_draws() !FrameSlot {
	r.batch.finish()
	// The batch counters are final after finish. They describe the 2D geometry this view will
	// record, independent of how many public API calls produced it.
	r.frame_stats.batch_quads = r.batch.quads
	r.frame_stats.batch_vertices = r.batch.vertices.len
	r.frame_stats.batch_draws = r.batch.draws.len
	r.frame_stats.batch_flushes = r.batch.flushes
	mesh_vertex_count := r.mesh_vertices.len
	mesh_index_count := r.mesh_indices.len
	sprite_count := r.sprite_instances.len + r.glow_instances.len
	instance_count := if r.instances.len > sprite_count { r.instances.len } else { sprite_count }
	mut frame := r.frames[r.frame_index]
	mut base_vertices := frame.base_vertices
	mut base_indices := frame.base_indices
	mut base_instances := frame.base_instances
	mut base_sprites := frame.base_sprites
	mut base_indirect := frame.base_indirect
	mut regions_need := base_instances + instance_count
	if base_sprites + sprite_count > regions_need {
		regions_need = base_sprites + sprite_count
	}
	if base_indirect + r.indirect_commands.len > regions_need {
		regions_need = base_indirect + r.indirect_commands.len
	}
	grew := r.ensure_geometry_capacity(base_vertices + mesh_vertex_count + r.batch.vertices.len,
		base_indices + mesh_index_count + r.batch.indices.len, regions_need)!
	if grew {
		// The replacement buffers are empty. No command has been recorded for this view yet (prepare
		// runs before the draws), so it restarts at the beginning; earlier views in the batch keep
		// the retired buffers alive through the commands already recorded in the open buffer.
		r.geometry_cursor = GeometryCursor{}
		base_vertices = 0
		base_indices = 0
		base_instances = 0
		base_sprites = 0
		base_indirect = 0
	}
	// Read the slot only after a possible growth: a resize installs a new buffer set in every slot.
	frame = r.frames[r.frame_index]
	frame.base_vertices = base_vertices
	frame.base_indices = base_indices
	frame.base_instances = base_instances
	frame.base_sprites = base_sprites
	frame.base_indirect = base_indirect
	r.frames[r.frame_index].base_vertices = base_vertices
	r.frames[r.frame_index].base_indices = base_indices
	r.frames[r.frame_index].base_instances = base_instances
	r.frames[r.frame_index].base_sprites = base_sprites
	r.frames[r.frame_index].base_indirect = base_indirect
	if mesh_vertex_count + r.batch.vertices.len > 0 || r.cached_draws.len > 0
		|| r.cached_instanced_draws.len > 0 || r.lit_draws.len > 0
		|| r.lit_instanced_draws.len > 0 || r.lit_masked_draws.len > 0
		|| r.lit_instanced_masked_draws.len > 0 || r.gpu_instanced_draws.len > 0
		|| r.indirect_draws.len > 0 || r.culled_draws.len > 0 || r.custom_draws.len > 0
		|| r.pbr_draws.len > 0 || r.pbr_masked_draws.len > 0 || r.pbr_blend_draws.len > 0
		|| r.pbr_instanced_draws.len > 0 || r.pbr_instanced_blend_draws.len > 0
		|| r.sprite_draws.len > 0 || r.glow_draws.len > 0 || r.glow_2d_draws.len > 0
		|| r.glow_2d_scene_draws.len > 0 {
		unsafe {
			mut vertex_dst := &Vertex(frame.vertex_buffer.mapped)
			for i, vertex in r.mesh_vertices {
				vertex_dst[base_vertices + i] = vertex
			}
			for i, vertex in r.batch.vertices {
				vertex_dst[base_vertices + mesh_vertex_count + i] = vertex
			}
			mut index_dst := &u32(frame.index_buffer.mapped)
			for i, index in r.mesh_indices {
				index_dst[base_indices + i] = index
			}
			for i, index in r.batch.indices {
				index_dst[base_indices + mesh_index_count + i] = index
			}
		}
		if r.instances.len > 0 {
			unsafe {
				mut instance_dst := &Instance(frame.instance_buffer.mapped)
				for i, instance in r.instances {
					instance_dst[base_instances + i] = instance
				}
			}
		}
		if r.sprite_instances.len > 0 || r.glow_instances.len > 0 {
			unsafe {
				mut sprite_dst := &SpriteInstance(frame.sprite_buffer.mapped)
				for i, instance in r.sprite_instances {
					sprite_dst[base_sprites + i] = instance
				}
				// Glow instances live after the sprites in the same buffer; their draws address them
				// with first_instance, so neither batch disturbs the other.
				for i, instance in r.glow_instances {
					sprite_dst[base_sprites + r.sprite_instances.len + i] = instance
				}
			}
		}
	}
	r.frame_stats.vertex_count = mesh_vertex_count + r.batch.vertices.len
	// Advance the batch cursor over this view's region, so the next view appends after it.
	r.geometry_cursor.vertices = base_vertices + mesh_vertex_count + r.batch.vertices.len
	r.geometry_cursor.indices = base_indices + mesh_index_count + r.batch.indices.len
	r.geometry_cursor.instances = base_instances + r.instances.len
	r.geometry_cursor.sprites = base_sprites + sprite_count
	r.geometry_cursor.indirect = base_indirect + r.indirect_commands.len
	return frame
}

// light_tile_stats reports the tile list built for the last recorded view: total tiles, lights in
// the fullest tile and an overflow count kept at zero because per-tile lists have no cap.
pub fn (r &Renderer) light_tile_stats() (int, int, int) {
	return r.tile_stats[0], r.tile_stats[1], r.tile_stats[2]
}

// project4 applies a row-major Mat4 to a vec4.
fn project4(m Mat4, v [4]f32) [4]f32 {
	return [
		m[0][0] * v[0] + m[0][1] * v[1] + m[0][2] * v[2] + m[0][3] * v[3],
		m[1][0] * v[0] + m[1][1] * v[1] + m[1][2] * v[2] + m[1][3] * v[3],
		m[2][0] * v[0] + m[2][1] * v[1] + m[2][2] * v[2] + m[2][3] * v[3],
		m[3][0] * v[0] + m[3][1] * v[1] + m[3][2] * v[2] + m[3][3] * v[3],
	]!
}

// fill_light_tiles rebuilds this view's 2D light lists in the frame's mapped tile storage buffer.
// A directional light is written into every tile, and each local light enters every tile its range
// reaches. Tile count and per-tile list length grow without a fixed cap; with the flag off the
// shader ignores the grid.
fn (mut r Renderer) fill_light_tiles(mut frame FrameSlot, view &View, width u32, height u32) ! {
	r.tile_stats = [0, 0, 0]!
	idx := frame.active_scene
	if frame.scenes.len == 0 || idx < 0 || idx >= frame.scenes.len {
		return
	}
	mut slot := frame.scenes[idx]
	if slot.tiles.mapped == unsafe { nil } {
		return
	}
	zero_grid := [f32(0), 0, 0, 0]!
	if !view.light_culling {
		unsafe {
			vmemcpy(slot.tiles.mapped, &zero_grid[0], 16)
		}
		frame.scenes[idx] = slot
		return
	}
	cols := int((width + u32(light_tile_px) - 1) / u32(light_tile_px))
	rows := int((height + u32(light_tile_px) - 1) / u32(light_tile_px))
	tiles := cols * rows
	mut vp := mat4_identity()
	mut has_vp := false
	if r.pbr_draws.len > 0 {
		vp = r.pbr_draws[0].view_projection
		has_vp = true
	} else if r.pbr_masked_draws.len > 0 {
		vp = r.pbr_masked_draws[0].view_projection
		has_vp = true
	} else if r.pbr_blend_draws.len > 0 {
		vp = r.pbr_blend_draws[0].view_projection
		has_vp = true
	} else if r.pbr_instanced_draws.len > 0 {
		vp = r.pbr_instanced_draws[0].view_projection
		has_vp = true
	} else if r.pbr_instanced_blend_draws.len > 0 {
		vp = r.pbr_instanced_blend_draws[0].view_projection
		has_vp = true
	} else if r.lit_draws.len > 0 {
		vp = r.lit_draws[0].view_projection
		has_vp = true
	} else if r.lit_instanced_draws.len > 0 {
		vp = r.lit_instanced_draws[0].view_projection
		has_vp = true
	} else if r.lit_masked_draws.len > 0 {
		vp = r.lit_masked_draws[0].view_projection
		has_vp = true
	} else if r.lit_instanced_masked_draws.len > 0 {
		vp = r.lit_instanced_masked_draws[0].view_projection
		has_vp = true
	}
	if view.lights.len == 0 || tiles <= 0 || !has_vp {
		unsafe {
			vmemcpy(slot.tiles.mapped, &zero_grid[0], 16)
		}
		frame.scenes[idx] = slot
		return
	}
	if r.tile_lists.len < tiles {
		r.tile_lists = [][]u32{len: tiles}
	} else {
		for tile in 0 .. tiles {
			mut list := r.tile_lists[tile]
			list.clear()
			r.tile_lists[tile] = list
		}
	}
	for index, light in view.lights {
		if light.kind == .directional {
			for tile in 0 .. tiles {
				r.tile_lists[tile] << u32(index)
			}
		}
	}
	for index, light in view.lights {
		if light.kind == .directional {
			continue
		}
		mut full := false
		mut x0 := 0
		mut x1 := cols - 1
		mut y0 := 0
		mut y1 := rows - 1
		mut min_px := f32(1.0e30)
		mut min_py := f32(1.0e30)
		mut max_px := f32(-1.0e30)
		mut max_py := f32(-1.0e30)
		for corner in 0 .. 8 {
			ox := if (corner & 1) == 0 { -light.range } else { light.range }
			oy := if (corner & 2) == 0 { -light.range } else { light.range }
			oz := if (corner & 4) == 0 { -light.range } else { light.range }
			clip := project4(vp, [light.position[0] + ox, light.position[1] + oy,
				light.position[2] + oz, f32(1.0)]!)
			if clip[3] <= 0.0001 {
				full = true
				break
			}
			px := (clip[0] / clip[3] * 0.5 + 0.5) * f32(width)
			py := (clip[1] / clip[3] * 0.5 + 0.5) * f32(height)
			if px < min_px {
				min_px = px
			}
			if px > max_px {
				max_px = px
			}
			if py < min_py {
				min_py = py
			}
			if py > max_py {
				max_py = py
			}
		}
		if !full {
			if max_px < 0.0 || min_px > f32(width) || max_py < 0.0 || min_py > f32(height) {
				continue
			}
			x0 = int(min_px / f32(light_tile_px))
			x1 = int(max_px / f32(light_tile_px))
			y0 = int(min_py / f32(light_tile_px))
			y1 = int(max_py / f32(light_tile_px))
			if x0 < 0 {
				x0 = 0
			}
			if x1 >= cols {
				x1 = cols - 1
			}
			if y0 < 0 {
				y0 = 0
			}
			if y1 >= rows {
				y1 = rows - 1
			}
		}
		for ty in y0 .. y1 + 1 {
			for tx in x0 .. x1 + 1 {
				tile := ty * cols + tx
				r.tile_lists[tile] << u32(index)
			}
		}
	}
	mut fullest := 0
	mut total_words := 1 + tiles
	for tile in 0 .. tiles {
		count := r.tile_lists[tile].len
		if count > fullest {
			fullest = count
		}
		total_words += (count + 3) / 4
	}
	if slot.tile_capacity < total_words {
		r.grow_scene_tiles(mut slot, total_words)!
	}
	mapped := slot.tiles.mapped
	if mapped == unsafe { nil } {
		return
	}
	if r.tile_scratch.len < total_words * 4 {
		r.tile_scratch = []f32{len: total_words * 4}
	}
	for i in 0 .. total_words * 4 {
		r.tile_scratch[i] = 0
	}
	r.tile_scratch[0] = f32(light_tile_px)
	r.tile_scratch[1] = f32(cols)
	r.tile_scratch[2] = f32(rows)
	r.tile_scratch[3] = 1.0
	mut cursor := 1 + tiles
	for tile in 0 .. tiles {
		list := r.tile_lists[tile]
		meta_base := (1 + tile) * 4
		r.tile_scratch[meta_base] = f32(cursor)
		r.tile_scratch[meta_base + 1] = f32(list.len)
		for k, light_index in list {
			word := cursor + k / 4
			lane := k % 4
			r.tile_scratch[word * 4 + lane] = f32(light_index)
		}
		cursor += (list.len + 3) / 4
	}
	unsafe {
		vmemcpy(mapped, &r.tile_scratch[0], total_words * 16)
	}
	frame.scenes[idx] = slot
	r.tile_stats = [tiles, fullest, 0]!
}

// record_world_draws records the scene pass. The frame is passed by mut reference so the frame that
// prepare_frame_draws returns after a possible growth reaches every caller (record_draws,
// end_view -> record_window_overlay). A caller that kept its pre-growth copy
// would upload into, or bind, a retired buffer.
fn (mut r Renderer) record_world_draws(cmd vulkan.CommandBuffer, mut frame FrameSlot, view &View,
	pipelines PipelineCache, sky Pipeline, width u32, height u32, prepared bool) ! {
	if !prepared {
		frame = r.prepare_frame_draws()!
	}
	r.fill_light_tiles(mut frame, view, width, height)!
	// The environment and shadow bindings belong to the view being recorded, so this frame samples the
	// sets the view named, falling back to the renderer defaults when a resource was destroyed since.
	shadow_set := r.view_shadow_descriptor(view)
	environment_set := r.view_environment_descriptor(view)
	gi_set := r.view_gi_descriptor(view)
	pipeline_3d := pipelines.get(.three_d, .alpha)
	pipeline_instanced := pipelines.get(.instanced, .alpha)
	pipeline_lit := pipelines.get(.lit, .alpha)
	pipeline_lit_instanced := pipelines.get(.lit_instanced, .alpha)
	pipeline_lit_masked := pipelines.get(.lit_masked, .alpha)
	pipeline_lit_instanced_masked := pipelines.get(.lit_instanced_masked, .alpha)
	mesh_vertex_count := r.mesh_vertices.len
	if mesh_vertex_count > 0 || r.sky_pending || r.cached_draws.len > 0
		|| r.cached_instanced_draws.len > 0 || r.lit_draws.len > 0
		|| r.lit_instanced_draws.len > 0 || r.lit_masked_draws.len > 0
		|| r.lit_instanced_masked_draws.len > 0 || r.gpu_instanced_draws.len > 0
		|| r.indirect_draws.len > 0 || r.culled_draws.len > 0 || r.custom_draws.len > 0
		|| r.pbr_draws.len > 0 || r.pbr_masked_draws.len > 0 || r.pbr_blend_draws.len > 0
		|| r.pbr_instanced_draws.len > 0 || r.pbr_instanced_blend_draws.len > 0 {
		if r.sky_pending && sky.handle != vulkan.Pipeline(0) {
			vulkan.cmd_bind_pipeline(cmd, .graphics, sky.handle)
			set := frame.scene_descriptor()
			vulkan.cmd_bind_descriptor_sets(cmd, .graphics, sky.layout, 0, 1, &set, 0, unsafe {
				nil
			})
			vulkan.cmd_draw(cmd, 3, 1, 0, 0)
			r.frame_stats.draw_calls++
			r.frame_stats.pipeline_binds++
		}
		// Blended PBR draws are recorded after opaque and masked geometry, so they composite back to
		// front: sort by the squared distance from the view's camera to each draw's model origin. A
		// large object's self-overlap still follows submission order, the usual object-sort
		// approximation. A view that never set a camera keeps insertion order at the origin.
		if r.pbr_blend_draws.len > 1 {
			camera := view.scene.camera_position
			for i in 0 .. r.pbr_blend_draws.len {
				// Row-major matrices carry the translation in the last column of the first three rows.
				model := r.pbr_blend_draws[i].model
				dx := model[0][3] - camera[0]
				dy := model[1][3] - camera[1]
				dz := model[2][3] - camera[2]
				r.pbr_blend_draws[i].camera_distance_sq = dx * dx + dy * dy + dz * dz
			}
			r.pbr_blend_draws.sort(a.camera_distance_sq > b.camera_distance_sq)
		}
		if r.pbr_draws.len > 0 {
			r.frame_stats.draw_calls += r.pbr_draws.len
			r.frame_stats.pipeline_binds++
			r.frame_stats.index_count += r.record_pbr_draws(cmd, r.pbr_draws,
				frame.scene_descriptor(), shadow_set, environment_set, gi_set, false, false)
		}
		if r.pbr_masked_draws.len > 0 {
			r.frame_stats.draw_calls += r.pbr_masked_draws.len
			r.frame_stats.pipeline_binds++
			r.frame_stats.index_count += r.record_pbr_draws(cmd, r.pbr_masked_draws,
				frame.scene_descriptor(), shadow_set, environment_set, gi_set, true, false)
		}
		if r.pbr_instanced_draws.len > 0 {
			r.frame_stats.draw_calls += r.pbr_instanced_draws.len
			r.frame_stats.pipeline_binds++
			for draw in r.pbr_instanced_draws {
				r.frame_stats.instance_count += int(draw.instance_count)
			}
			r.frame_stats.index_count += r.record_pbr_instanced_draws(cmd,
				r.pbr_instanced_draws, frame.instance_buffer.handle,
				frame.instance_byte_offset(), frame.scene_descriptor(), shadow_set,
				environment_set, gi_set)
		}
		if r.pbr_blend_draws.len > 0 {
			r.frame_stats.draw_calls += r.pbr_blend_draws.len
			r.frame_stats.pipeline_binds++
			r.frame_stats.index_count += r.record_pbr_draws(cmd, r.pbr_blend_draws,
				frame.scene_descriptor(), shadow_set, environment_set, gi_set, false, true)
		}
		if r.pbr_instanced_blend_draws.len > 0 {
			r.frame_stats.draw_calls += r.pbr_instanced_blend_draws.len
			r.frame_stats.pipeline_binds++
			for draw in r.pbr_instanced_blend_draws {
				r.frame_stats.instance_count += int(draw.instance_count)
			}
			r.frame_stats.index_count += r.record_pbr_instanced_draws(cmd,
				r.pbr_instanced_blend_draws, frame.instance_buffer.handle,
				frame.instance_byte_offset(), frame.scene_descriptor(), shadow_set,
				environment_set, gi_set)
		}
		if r.mesh_draws.len > 0 {
			bind_frame_geometry(cmd, frame)
			r.frame_stats.draw_calls += r.mesh_draws.len
			for draw in r.mesh_draws {
				r.frame_stats.index_count += int(draw.index_count)
			}
			record_mesh_draws(cmd, r.mesh_draws, pipeline_3d)
		}
		if r.cached_draws.len > 0 {
			r.frame_stats.draw_calls += r.cached_draws.len
			vulkan.cmd_bind_pipeline(cmd, .graphics, pipeline_3d.handle)
			r.frame_stats.pipeline_binds++
			for draw in r.cached_draws {
				mut cached_vertex := draw.vertex_buffer
				cached_offset := u64(0)
				vulkan.cmd_bind_vertex_buffers(cmd, 0, 1, &cached_vertex, &cached_offset)
				vulkan.cmd_bind_index_buffer(cmd, draw.index_buffer, 0, .uint32)
				set := draw.descriptor
				vulkan.cmd_bind_descriptor_sets(cmd, .graphics, pipeline_3d.layout, 0, 1, &set,
					0, unsafe { nil })
				matrix := draw.mvp
				vulkan.cmd_push_constants(cmd, pipeline_3d.layout, vulkan.shader_stage_vertex_bit,
					0, u32(sizeof(Mat4)), unsafe { voidptr(&matrix[0][0]) })
				vulkan.cmd_draw_indexed(cmd, draw.index_count, 1, 0, 0, 0)
				r.frame_stats.index_count += int(draw.index_count)
			}
		}
		if r.instanced_draws.len > 0 {
			bind_frame_geometry(cmd, frame)
			mut instance_buffer := frame.instance_buffer.handle
			instance_offset := frame.instance_byte_offset()
			vulkan.cmd_bind_vertex_buffers(cmd, 1, 1, &instance_buffer, &instance_offset)
			vulkan.cmd_bind_pipeline(cmd, .graphics, pipeline_instanced.handle)
			set := r.white.descriptor
			vulkan.cmd_bind_descriptor_sets(cmd, .graphics, pipeline_instanced.layout, 0, 1, &set,
				0, unsafe { nil })
			for draw in r.instanced_draws {
				vp := draw.view_projection
				vulkan.cmd_push_constants(cmd, pipeline_instanced.layout,
					vulkan.shader_stage_vertex_bit, 0, u32(sizeof(Mat4)), unsafe {
						voidptr(&vp[0][0])
					})
				vulkan.cmd_draw_indexed(cmd, draw.index_count, draw.instance_count,
					draw.first_index, i32(draw.vertex_base), draw.first_instance)
				r.frame_stats.draw_calls++
				r.frame_stats.index_count += int(draw.index_count)
				r.frame_stats.instance_count += int(draw.instance_count)
			}
		}
		if r.cached_instanced_draws.len > 0 {
			mut instance_buffer := frame.instance_buffer.handle
			instance_offset := frame.instance_byte_offset()
			vulkan.cmd_bind_vertex_buffers(cmd, 1, 1, &instance_buffer, &instance_offset)
			vulkan.cmd_bind_pipeline(cmd, .graphics, pipeline_instanced.handle)
			r.frame_stats.pipeline_binds++
			set := r.white.descriptor
			vulkan.cmd_bind_descriptor_sets(cmd, .graphics, pipeline_instanced.layout, 0, 1, &set,
				0, unsafe { nil })
			for draw in r.cached_instanced_draws {
				mut cached_vertex := draw.vertex_buffer
				cached_offset := u64(0)
				vulkan.cmd_bind_vertex_buffers(cmd, 0, 1, &cached_vertex, &cached_offset)
				vulkan.cmd_bind_index_buffer(cmd, draw.index_buffer, 0, .uint32)
				vp := draw.view_projection
				vulkan.cmd_push_constants(cmd, pipeline_instanced.layout,
					vulkan.shader_stage_vertex_bit, 0, u32(sizeof(Mat4)), unsafe {
						voidptr(&vp[0][0])
					})
				vulkan.cmd_draw_indexed(cmd, draw.index_count, draw.instance_count, 0, 0,
					draw.first_instance)
				r.frame_stats.draw_calls++
				r.frame_stats.index_count += int(draw.index_count)
				r.frame_stats.instance_count += int(draw.instance_count)
			}
		}
		if r.gpu_instanced_draws.len > 0 {
			vulkan.cmd_bind_pipeline(cmd, .graphics, pipeline_instanced.handle)
			r.frame_stats.pipeline_binds++
			set := r.white.descriptor
			vulkan.cmd_bind_descriptor_sets(cmd, .graphics, pipeline_instanced.layout, 0, 1, &set,
				0, unsafe { nil })
			for draw in r.gpu_instanced_draws {
				mut gpu_vertex := draw.vertex_buffer
				gpu_offset := u64(0)
				vulkan.cmd_bind_vertex_buffers(cmd, 0, 1, &gpu_vertex, &gpu_offset)
				vulkan.cmd_bind_index_buffer(cmd, draw.index_buffer, 0, .uint32)
				mut gpu_instances := draw.instance_buffer
				gpu_instance_offset := draw.instance_offset
				vulkan.cmd_bind_vertex_buffers(cmd, 1, 1, &gpu_instances, &gpu_instance_offset)
				vp := draw.view_projection
				vulkan.cmd_push_constants(cmd, pipeline_instanced.layout,
					vulkan.shader_stage_vertex_bit, 0, u32(sizeof(Mat4)), unsafe {
						voidptr(&vp[0][0])
					})
				vulkan.cmd_draw_indexed(cmd, draw.index_count, draw.instance_count, 0, 0, 0)
				r.frame_stats.draw_calls++
				r.frame_stats.index_count += int(draw.index_count)
				r.frame_stats.instance_count += int(draw.instance_count)
			}
		}
		if r.indirect_draws.len > 0 {
			unsafe {
				mut indirect_dst := &IndirectCommand(frame.indirect_buffer.mapped)
				for i, command in r.indirect_commands {
					indirect_dst[frame.base_indirect + i] = command
				}
			}
			mut instance_buffer := frame.instance_buffer.handle
			instance_offset := frame.instance_byte_offset()
			vulkan.cmd_bind_vertex_buffers(cmd, 1, 1, &instance_buffer, &instance_offset)
			vulkan.cmd_bind_pipeline(cmd, .graphics, pipeline_instanced.handle)
			r.frame_stats.pipeline_binds++
			set := r.white.descriptor
			vulkan.cmd_bind_descriptor_sets(cmd, .graphics, pipeline_instanced.layout, 0, 1, &set,
				0, unsafe { nil })
			for draw in r.indirect_draws {
				mut indirect_vertex := draw.vertex_buffer
				indirect_voff := u64(0)
				vulkan.cmd_bind_vertex_buffers(cmd, 0, 1, &indirect_vertex, &indirect_voff)
				vulkan.cmd_bind_index_buffer(cmd, draw.index_buffer, 0, .uint32)
				vp := draw.view_projection
				vulkan.cmd_push_constants(cmd, pipeline_instanced.layout,
					vulkan.shader_stage_vertex_bit, 0, u32(sizeof(Mat4)), unsafe {
						voidptr(&vp[0][0])
					})
				if r.device.multi_draw_indirect {
					vulkan.cmd_draw_indexed_indirect(cmd, frame.indirect_buffer.handle,
						u64(frame.indirect_command_base() + draw.command_offset) * u64(sizeof(IndirectCommand)),
						draw.command_count, u32(sizeof(IndirectCommand)))
				} else {
					for c in 0 .. int(draw.command_count) {
						vulkan.cmd_draw_indexed_indirect(cmd, frame.indirect_buffer.handle,
							u64(frame.indirect_command_base() + draw.command_offset + u32(c)) * u64(sizeof(IndirectCommand)),
							1, u32(sizeof(IndirectCommand)))
					}
				}
				r.frame_stats.draw_calls += int(draw.command_count)
			}
			for command in r.indirect_commands {
				r.frame_stats.index_count += int(command.index_count)
				r.frame_stats.instance_count += int(command.instance_count)
			}
		}
		if r.culled_draws.len > 0 {
			vulkan.cmd_bind_pipeline(cmd, .graphics, pipeline_instanced.handle)
			r.frame_stats.pipeline_binds++
			set := r.white.descriptor
			vulkan.cmd_bind_descriptor_sets(cmd, .graphics, pipeline_instanced.layout, 0, 1, &set,
				0, unsafe { nil })
			for draw in r.culled_draws {
				mut vertex := draw.vertex_buffer
				vertex_offset := u64(0)
				vulkan.cmd_bind_vertex_buffers(cmd, 0, 1, &vertex, &vertex_offset)
				vulkan.cmd_bind_index_buffer(cmd, draw.index_buffer, 0, .uint32)
				mut instance_buffer := draw.instance_buffer
				instance_offset := u64(0)
				vulkan.cmd_bind_vertex_buffers(cmd, 1, 1, &instance_buffer, &instance_offset)
				vp := draw.view_projection
				vulkan.cmd_push_constants(cmd, pipeline_instanced.layout,
					vulkan.shader_stage_vertex_bit, 0, u32(sizeof(Mat4)), unsafe {
						voidptr(&vp[0][0])
					})
				if r.device.draw_indirect_count {
					vulkan.cmd_draw_indexed_indirect_count(cmd, draw.command_buffer, 0,
						draw.count_buffer, 0, draw.command_count, u32(sizeof(IndirectCommand)))
					r.frame_stats.draw_calls++
				} else if r.device.multi_draw_indirect {
					vulkan.cmd_draw_indexed_indirect(cmd, draw.command_buffer, 0,
						draw.command_count, u32(sizeof(IndirectCommand)))
					r.frame_stats.draw_calls++
				} else {
					for c in 0 .. int(draw.command_count) {
						vulkan.cmd_draw_indexed_indirect(cmd, draw.command_buffer,
							u64(c) * u64(sizeof(IndirectCommand)), 1,
							u32(sizeof(IndirectCommand)))
						r.frame_stats.draw_calls++
					}
				}
				r.frame_stats.index_count += int(draw.index_count) * int(draw.command_count)
			}
		}
		if r.lit_draws.len > 0 && pipeline_lit.handle != vulkan.Pipeline(0) {
			vulkan.cmd_bind_pipeline(cmd, .graphics, pipeline_lit.handle)
			r.frame_stats.pipeline_binds++
			bind_lit_scene_sets(cmd, pipeline_lit.layout, frame.scene_descriptor(),
				shadow_set)
			mut bound_texture := vulkan.DescriptorSet(0)
			mut bound_vertex := vulkan.Buffer(0)
			mut bound_index := vulkan.Buffer(0)
			for draw in r.lit_draws {
				if draw.vertex_buffer != bound_vertex {
					mut lit_vertex := draw.vertex_buffer
					lit_offset := u64(0)
					vulkan.cmd_bind_vertex_buffers(cmd, 0, 1, &lit_vertex, &lit_offset)
					bound_vertex = draw.vertex_buffer
				}
				if draw.index_buffer != bound_index {
					vulkan.cmd_bind_index_buffer(cmd, draw.index_buffer, 0, .uint32)
					bound_index = draw.index_buffer
				}
				if draw.descriptor != bound_texture {
					bind_lit_texture(cmd, pipeline_lit.layout, draw.descriptor)
					bound_texture = draw.descriptor
				}
				push := LitPush{
					view_projection: draw.view_projection
					model:           draw.model
				}
				vulkan.cmd_push_constants(cmd, pipeline_lit.layout,
					vulkan.shader_stage_vertex_bit, 0, u32(sizeof(LitPush)), unsafe {
						voidptr(&push)
					})
				vulkan.cmd_draw_indexed(cmd, draw.index_count, 1, 0, 0, 0)
				r.frame_stats.draw_calls++
				r.frame_stats.index_count += int(draw.index_count)
			}
		}
		if r.lit_instanced_draws.len > 0 && pipeline_lit_instanced.handle != vulkan.Pipeline(0) {
			mut instance_buffer := frame.instance_buffer.handle
			instance_offset := frame.instance_byte_offset()
			vulkan.cmd_bind_vertex_buffers(cmd, 1, 1, &instance_buffer, &instance_offset)
			vulkan.cmd_bind_pipeline(cmd, .graphics, pipeline_lit_instanced.handle)
			r.frame_stats.pipeline_binds++
			bind_lit_scene_sets(cmd, pipeline_lit_instanced.layout, frame.scene_descriptor(),
				shadow_set)
			mut bound_texture := vulkan.DescriptorSet(0)
			mut bound_vertex := vulkan.Buffer(0)
			mut bound_index := vulkan.Buffer(0)
			for draw in r.lit_instanced_draws {
				if draw.vertex_buffer != bound_vertex {
					mut lit_vertex := draw.vertex_buffer
					lit_offset := u64(0)
					vulkan.cmd_bind_vertex_buffers(cmd, 0, 1, &lit_vertex, &lit_offset)
					bound_vertex = draw.vertex_buffer
				}
				if draw.index_buffer != bound_index {
					vulkan.cmd_bind_index_buffer(cmd, draw.index_buffer, 0, .uint32)
					bound_index = draw.index_buffer
				}
				if draw.descriptor != bound_texture {
					bind_lit_texture(cmd, pipeline_lit_instanced.layout, draw.descriptor)
					bound_texture = draw.descriptor
				}
				vp := draw.view_projection
				vulkan.cmd_push_constants(cmd, pipeline_lit_instanced.layout,
					vulkan.shader_stage_vertex_bit, 0, u32(sizeof(Mat4)), unsafe {
						voidptr(&vp[0][0])
					})
				vulkan.cmd_draw_indexed(cmd, draw.index_count, draw.instance_count, 0, 0,
					draw.first_instance)
				r.frame_stats.draw_calls++
				r.frame_stats.index_count += int(draw.index_count)
				r.frame_stats.instance_count += int(draw.instance_count)
			}
		}
		if r.lit_masked_draws.len > 0 && pipeline_lit_masked.handle != vulkan.Pipeline(0) {
			vulkan.cmd_bind_pipeline(cmd, .graphics, pipeline_lit_masked.handle)
			r.frame_stats.pipeline_binds++
			bind_lit_scene_sets(cmd, pipeline_lit_masked.layout, frame.scene_descriptor(),
				shadow_set)
			mut bound_texture := vulkan.DescriptorSet(0)
			mut bound_vertex := vulkan.Buffer(0)
			mut bound_index := vulkan.Buffer(0)
			for draw in r.lit_masked_draws {
				if draw.vertex_buffer != bound_vertex {
					mut lit_vertex := draw.vertex_buffer
					lit_offset := u64(0)
					vulkan.cmd_bind_vertex_buffers(cmd, 0, 1, &lit_vertex, &lit_offset)
					bound_vertex = draw.vertex_buffer
				}
				if draw.index_buffer != bound_index {
					vulkan.cmd_bind_index_buffer(cmd, draw.index_buffer, 0, .uint32)
					bound_index = draw.index_buffer
				}
				if draw.descriptor != bound_texture {
					bind_lit_texture(cmd, pipeline_lit_masked.layout, draw.descriptor)
					bound_texture = draw.descriptor
				}
				push := LitPush{
					view_projection: draw.view_projection
					model:           draw.model
				}
				vulkan.cmd_push_constants(cmd, pipeline_lit_masked.layout,
					vulkan.shader_stage_vertex_bit, 0, u32(sizeof(LitPush)), unsafe {
						voidptr(&push)
					})
				vulkan.cmd_draw_indexed(cmd, draw.index_count, 1, 0, 0, 0)
				r.frame_stats.draw_calls++
				r.frame_stats.index_count += int(draw.index_count)
			}
		}
		if r.lit_instanced_masked_draws.len > 0
			&& pipeline_lit_instanced_masked.handle != vulkan.Pipeline(0) {
			mut instance_buffer := frame.instance_buffer.handle
			instance_offset := frame.instance_byte_offset()
			vulkan.cmd_bind_vertex_buffers(cmd, 1, 1, &instance_buffer, &instance_offset)
			vulkan.cmd_bind_pipeline(cmd, .graphics, pipeline_lit_instanced_masked.handle)
			r.frame_stats.pipeline_binds++
			bind_lit_scene_sets(cmd, pipeline_lit_instanced_masked.layout, frame.scene_descriptor(),
				shadow_set)
			mut bound_texture := vulkan.DescriptorSet(0)
			mut bound_vertex := vulkan.Buffer(0)
			mut bound_index := vulkan.Buffer(0)
			for draw in r.lit_instanced_masked_draws {
				if draw.vertex_buffer != bound_vertex {
					mut lit_vertex := draw.vertex_buffer
					lit_offset := u64(0)
					vulkan.cmd_bind_vertex_buffers(cmd, 0, 1, &lit_vertex, &lit_offset)
					bound_vertex = draw.vertex_buffer
				}
				if draw.index_buffer != bound_index {
					vulkan.cmd_bind_index_buffer(cmd, draw.index_buffer, 0, .uint32)
					bound_index = draw.index_buffer
				}
				if draw.descriptor != bound_texture {
					bind_lit_texture(cmd, pipeline_lit_instanced_masked.layout, draw.descriptor)
					bound_texture = draw.descriptor
				}
				vp := draw.view_projection
				vulkan.cmd_push_constants(cmd, pipeline_lit_instanced_masked.layout,
					vulkan.shader_stage_vertex_bit, 0, u32(sizeof(Mat4)), unsafe {
						voidptr(&vp[0][0])
					})
				vulkan.cmd_draw_indexed(cmd, draw.index_count, draw.instance_count, 0, 0,
					draw.first_instance)
				r.frame_stats.draw_calls++
				r.frame_stats.index_count += int(draw.index_count)
				r.frame_stats.instance_count += int(draw.instance_count)
			}
		}
		if r.custom_draws.len > 0 {
			r.record_custom_draws(cmd, frame)
		}
		if r.transparent_draws.len > 0 {
			bind_frame_geometry(cmd, frame)
			mut sorted := r.transparent_draws.clone()
			sorted.sort_with_compare(fn (a &MeshDraw, b &MeshDraw) int {
				if a.depth > b.depth {
					return -1
				}
				if a.depth < b.depth {
					return 1
				}
				return 0
			})
			r.frame_stats.draw_calls += sorted.len
			for draw in sorted {
				r.frame_stats.index_count += int(draw.index_count)
			}
			r.record_transparent_draws(cmd, sorted, pipelines)
		}
	}
	// Glow sprites recorded with draw_sprites_scene land in the HDR scene, before
	// the resolve, so bloom, the radial smear and the shockwave bend them like
	// any other light in the frame.
	r.record_sprite_draws(cmd, frame, r.scene_sprite_draws, pipelines, width, height)
	// SDF glows last in the scene: world-space billboards test against opaque depth, and 2D ones
	// drawn with draw_glow_2d_scene are tonemapped with the rest of the scene.
	r.record_glow_draws(cmd, frame, r.glow_draws, pipelines.get(.glow, .alpha),
		ortho_matrix(width, height))
	r.record_glow_draws(cmd, frame, r.glow_2d_scene_draws, pipelines.get(.glow_2d, .alpha),
		ortho_matrix(width, height))
}

// Records a sprite batch. Scene sprites and overlay sprites share this: the
// ortho matrix maps pixel coordinates to clip space, which is pass-independent,
// so the only difference is which pass the caller records into.
fn (mut r Renderer) record_sprite_draws(cmd vulkan.CommandBuffer, frame FrameSlot,
	draws []SpriteDraw, pipelines PipelineCache, width u32, height u32) {
	if draws.len == 0 {
		return
	}
	ortho := ortho_matrix(width, height)
	mut sprite_buffer := frame.sprite_buffer.handle
	sprite_offset := frame.sprite_byte_offset()
	vulkan.cmd_bind_vertex_buffers(cmd, 1, 1, &sprite_buffer, &sprite_offset)
	mut cache := pipelines
	mut bound := Pipeline{}
	for draw in draws {
		mut pipeline := cache.get(.sprites, draw.blend)
		mut params := [f32(0), 0, 0, 0]!
		custom := draw.material_id != 0
		if custom {
			material := r.sprite_materials[draw.material_id] or { continue }
			params = material.params
			pipeline = cache.fetch_sprite_material(r.device, r.descriptor_layout, draw.blend,
				draw.material_id, material.fragment_words) or { continue }
		}
		if pipeline.handle == vulkan.Pipeline(0) {
			continue
		}
		if pipeline.handle != bound.handle {
			vulkan.cmd_bind_pipeline(cmd, .graphics, pipeline.handle)
			if !custom {
				vulkan.cmd_push_constants(cmd, pipeline.layout, vulkan.shader_stage_vertex_bit,
					0, u32(sizeof(Mat4)), unsafe { voidptr(&ortho[0][0]) })
			}
			r.frame_stats.pipeline_binds++
			bound = pipeline
		}
		if custom {
			push := SpriteMaterialPush{
				projection: ortho
				params:     params
			}
			vulkan.cmd_push_constants(cmd, pipeline.layout,
				vulkan.shader_stage_vertex_bit | vulkan.shader_stage_fragment_bit, 0,
				u32(sizeof(SpriteMaterialPush)), unsafe { voidptr(&push) })
		}
		mut quad_vertex := draw.vertex_buffer
		quad_offset := u64(0)
		vulkan.cmd_bind_vertex_buffers(cmd, 0, 1, &quad_vertex, &quad_offset)
		vulkan.cmd_bind_index_buffer(cmd, draw.index_buffer, 0, .uint32)
		set := draw.descriptor
		vulkan.cmd_bind_descriptor_sets(cmd, .graphics, pipeline.layout, 0, 1, &set,
			0, unsafe { nil })
		r.frame_stats.texture_binds++
		vulkan.cmd_draw_indexed(cmd, draw.index_count, draw.instance_count, 0, 0,
			draw.first_instance)
		r.frame_stats.draw_calls++
		r.frame_stats.sprite_draws++
		r.frame_stats.sprite_quads += int(draw.instance_count)
		r.frame_stats.index_count += int(draw.index_count)
		r.frame_stats.instance_count += int(draw.instance_count)
	}
}

// record_overlay_draws only reads the frame: growth happens in the scene pass, so a value parameter
// is enough and keeps the mut chain limited to the calls that can replace the buffers.
fn (mut r Renderer) record_overlay_draws(cmd vulkan.CommandBuffer, frame FrameSlot,
	pipelines PipelineCache, width u32, height u32) {
	mesh_vertex_count := r.mesh_vertices.len
	mesh_index_count := r.mesh_indices.len
	r.record_sprite_draws(cmd, frame, r.sprite_draws, pipelines, width, height)
	r.record_glow_draws(cmd, frame, r.glow_2d_draws, pipelines.get(.glow_2d, .alpha),
		ortho_matrix(width, height))
	if r.batch.vertices.len > 0 {
		bind_frame_geometry(cmd, frame)
		ortho := ortho_matrix(width, height)
		full_scissor := vulkan.Rect2D{
			extent: vulkan.Extent2D{
				width:  width
				height: height
			}
		}
		mut bound := Pipeline{}
		for draw in r.batch.draws {
			pipeline := if draw.style == .sdf_text {
				pipelines.get(.sdf_text, .alpha)
			} else {
				pipelines.get(.two_d, draw.blend)
			}
			if pipeline.handle == vulkan.Pipeline(0) {
				continue
			}
			if pipeline.handle != bound.handle {
				vulkan.cmd_bind_pipeline(cmd, .graphics, pipeline.handle)
				vulkan.cmd_push_constants(cmd, pipeline.layout,
					vulkan.shader_stage_vertex_bit, 0, u32(sizeof(Mat4)), unsafe {
						voidptr(&ortho[0][0])
					})
				bound = pipeline
			}
			if draw.clip.enabled {
				scissor := vulkan.Rect2D{
					offset: vulkan.Offset2D{
						x: i32(draw.clip.x)
						y: i32(draw.clip.y)
					}
					extent: vulkan.Extent2D{
						width:  u32(draw.clip.width)
						height: u32(draw.clip.height)
					}
				}
				vulkan.cmd_set_scissor(cmd, 0, 1, &scissor)
			}
			set := draw.descriptor
			vulkan.cmd_bind_descriptor_sets(cmd, .graphics, pipeline.layout, 0, 1, &set, 0,
				unsafe { nil })
			r.frame_stats.texture_binds++
			vulkan.cmd_draw_indexed(cmd, draw.index_count, 1,
				u32(mesh_index_count) + draw.first_index, i32(mesh_vertex_count), 0)
			if draw.clip.enabled {
				vulkan.cmd_set_scissor(cmd, 0, 1, &full_scissor)
			}
			r.frame_stats.draw_calls++
		}
		r.frame_stats.index_count += r.batch.indices.len
		r.frame_stats.uploaded_bytes += r.batch.vertices.len * int(sizeof(Vertex)) +
			r.batch.indices.len * int(sizeof(u32))
	}
}

// record_draws records the world draws and then the 2D overlay draws for a target or legacy window
// pass. It is the shared recording path for views that do not split the passes.
fn (mut r Renderer) record_draws(cmd vulkan.CommandBuffer, mut frame FrameSlot, view &View,
	pipelines PipelineCache, sky Pipeline, width u32, height u32) ! {
	r.record_world_draws(cmd, mut frame, view, pipelines, sky, width, height, false)!
	r.record_overlay_draws(cmd, frame, pipelines, width, height)
}

// record_soft_draws draws the deferred soft particle batches into the scene colour after the scene
// pass. The scene depth is sampled from set 1, not attached, so a particle fades where it meets
// opaque geometry. The draw order is far to near inside the deferred list.
fn (mut r Renderer) record_soft_draws(cmd vulkan.CommandBuffer, frame FrameSlot,
	soft &SoftParticles, set_index int) {
	if r.soft_draws.len == 0 || soft.sets.len == 0 {
		return
	}
	r.soft_draws.sort(a.depth > b.depth)
	depth_set := soft.sets[set_index]
	bind_frame_geometry(cmd, frame)
	mut bound := Pipeline{}
	for draw in r.soft_draws {
		pipeline := soft.pipeline(draw.blend)
		if pipeline.handle == vulkan.Pipeline(0) {
			continue
		}
		if pipeline.handle != bound.handle {
			vulkan.cmd_bind_pipeline(cmd, .graphics, pipeline.handle)
			r.frame_stats.pipeline_binds++
			bound = pipeline
		}
		texture_set := draw.descriptor
		vulkan.cmd_bind_descriptor_sets(cmd, .graphics, pipeline.layout, 0, 1, &texture_set, 0,
			unsafe { nil })
		vulkan.cmd_bind_descriptor_sets(cmd, .graphics, pipeline.layout, 1, 1, &depth_set, 0,
			unsafe { nil })
		stages := vulkan.shader_stage_vertex_bit | vulkan.shader_stage_fragment_bit
		matrix := draw.mvp
		vulkan.cmd_push_constants(cmd, pipeline.layout, stages, 0, u32(sizeof(Mat4)), unsafe {
			voidptr(&matrix[0][0])
		})
		params := [draw.soft_near, draw.soft_far, draw.soft_distance, 0.0]!
		vulkan.cmd_push_constants(cmd, pipeline.layout, stages, u32(sizeof(Mat4)), u32(16), unsafe {
			voidptr(&params[0])
		})
		vulkan.cmd_draw_indexed(cmd, draw.index_count, 1, draw.first_index, i32(draw.vertex_base),
			0)
		r.frame_stats.draw_calls++
		r.frame_stats.index_count += int(draw.index_count)
	}
}

// PBR window mode: the scene pass has ended and its RGBA16F colour image is readable. Tonemap it
// into the UNORM swapchain image, then record the sprites/2D overlay in the same colour-only pass.
fn (mut r Renderer) record_window_overlay(frame FrameSlot) ! {
	if !r.options.hdr {
		return
	}
	image_i := int(r.image_index)
	scene_i := r.frame_index
	// The scene pass ended in shader-read layout; make its colour writes visible to the tonemap
	// fragment shader before the overlay pass samples the image.
	scene_color := if r.window_scene.samples > 1 {
		r.window_scene.resolve_images[scene_i]
	} else {
		r.window_scene.images[scene_i]
	}
	r.frames[r.frame_index].recorder.sampled_color_barrier(scene_color)
	extent := r.swapchain.extent
	scene_extent := vulkan.Extent2D{
		width:  r.window_scene.width
		height: r.window_scene.height
	}
	if r.soft_draws.len > 0 {
		// The scene depth is already in shader-read layout: the scene pass left it there when it
		// knew soft draws were waiting. Draw the particles into the resolved scene colour before
		// the tonemap, then hand the colour back in sampled layout.
		scene_depth := r.window_scene.depth_images[scene_i]
		scene_view := if r.window_scene.samples > 1 {
			r.window_scene.resolve_views[scene_i]
		} else {
			r.window_scene.views[scene_i]
		}
		r.frames[r.frame_index].recorder.sampled_depth_barrier(scene_depth)
		r.frames[r.frame_index].recorder.enter_attachments(PassImages{
			color:      scene_color
			color_from: .shader_read_only_optimal
		})
		r.frames[r.frame_index].recorder.begin_pass(DynamicAttachments{
			color_view:    scene_view
			color_layout:  .color_attachment_optimal
			color_format:  vulkan.Format.r16_g16_b16_a16_sfloat
			color_samples: vulkan.sample_count_1_bit
			area:          vulkan.Rect2D{
				offset: vulkan.Offset2D{}
				extent: scene_extent
			}
			load_color:    true
		})!
		r.record_soft_draws(frame.cmd, frame, &r.window_scene.soft, scene_i)
		r.frames[r.frame_index].recorder.end_pass()
		r.frames[r.frame_index].recorder.leave_attachments(PassImages{
			color: scene_color
		}, .shader_read_only_optimal, .undefined)
		r.frames[r.frame_index].recorder.sampled_color_barrier(scene_color)
	}
	r.frames[r.frame_index].recorder.enter_attachments(PassImages{
		color: r.swapchain.images[image_i]
	})
	attachments := DynamicAttachments{
		color_view:    r.swapchain.views[image_i]
		color_layout:  .color_attachment_optimal
		color_format:  r.swapchain.format
		color_samples: vulkan.sample_count_1_bit
		area:          vulkan.Rect2D{
			offset: vulkan.Offset2D{}
			extent: extent
		}
		clear_color:   [f32(0.0), 0.0, 0.0, 1.0]!
	}
	r.frames[r.frame_index].recorder.begin_pass(attachments)!
	vulkan.cmd_bind_pipeline(frame.cmd, .graphics, r.window_scene.tonemap_pipeline.handle)
	set := r.window_scene.tonemap_sets[scene_i]
	vulkan.cmd_bind_descriptor_sets(frame.cmd, .graphics, r.window_scene.tonemap_pipeline.layout,
		0, 1, &set, 0, unsafe { nil })
	push := r.postfx_push()
	vulkan.cmd_push_constants(frame.cmd, r.window_scene.tonemap_pipeline.layout,
		vulkan.shader_stage_fragment_bit, 0, u32(sizeof(PostFxPush)), unsafe { voidptr(&push) })
	// A content rectangle presents the tonemapped scene inside a centered window and leaves the
	// rest of the swapchain black. The overlay draws after the reset cover the full swapchain, and
	// the 2D camera places its design rectangle inside the same window.
	cx := r.content_rect_x
	cy := r.content_rect_y
	cw := if r.content_rect_w == 0 { extent.width } else { r.content_rect_w }
	ch := if r.content_rect_h == 0 { extent.height } else { r.content_rect_h }
	if cw > 0 && ch > 0 && cx + cw <= extent.width && cy + ch <= extent.height {
		content_viewport := vulkan.Viewport{
			x:         f32(cx)
			y:         f32(cy)
			width:     f32(cw)
			height:    f32(ch)
			min_depth: 0.0
			max_depth: 1.0
		}
		content_scissor := vulkan.Rect2D{
			offset: vulkan.Offset2D{
				x: i32(cx)
				y: i32(cy)
			}
			extent: vulkan.Extent2D{
				width:  cw
				height: ch
			}
		}
		vulkan.cmd_set_viewport(frame.cmd, 0, 1, &content_viewport)
		vulkan.cmd_set_scissor(frame.cmd, 0, 1, &content_scissor)
	}
	vulkan.cmd_draw(frame.cmd, 3, 1, 0, 0)
	r.frame_stats.draw_calls++
	r.frame_stats.pipeline_binds++
	if r.content_rect_w != 0 && r.content_rect_h != 0 {
		full_viewport := vulkan.Viewport{
			width:     f32(extent.width)
			height:    f32(extent.height)
			min_depth: 0.0
			max_depth: 1.0
		}
		full_scissor := vulkan.Rect2D{
			extent: extent
		}
		vulkan.cmd_set_viewport(frame.cmd, 0, 1, &full_viewport)
		vulkan.cmd_set_scissor(frame.cmd, 0, 1, &full_scissor)
	}
	r.record_overlay_draws(frame.cmd, frame, r.window_scene.overlay_pipelines, r.width, r.height)
	r.frames[r.frame_index].recorder.end_pass()
	r.frames[r.frame_index].recorder.leave_attachments(PassImages{
		color: r.swapchain.images[image_i]
	}, .present_src_khr, .undefined)
}

// end_window_view replays the view's scene, SSAO and overlay passes, records an optional capture,
// submits the frame and presents it. It advances the frame slot for the next begin.
fn (mut r Renderer) end_window_view(mut view View) ! {
	r.check_owner_thread()
	if !r.frame_active {
		return error('end_view called while no frame is active')
	}
	if r.target_active {
		return error('end_view called while an offscreen frame is active')
	}
	if !r.has_swapchain() {
		return error('end_view needs a window renderer; create a target view instead')
	}
	mut frame := r.frames[r.frame_index]
	r.write_scene(view, mut frame)!
	// The HDR PBR AO path deferred its scene pass so it can write current-frame depth first. The
	// prepass and AO pass run under the ssao marker, then the scene pass opens and replays the
	// queued draws. The scope's ssao entry is skipped below because this block already recorded it.
	defer_scene := r.ssao_window.active && r.options.hdr && r.options.pbr
	if defer_scene {
		frame = r.prepare_frame_draws()!
		r.gpu_pass_begin('ssao')
		r.record_pbr_depth_prepass(frame, view)!
		r.record_window_ssao()!
		r.gpu_pass_end()
		r.begin_window_scene_pass(mut view)!
	}
	image_i := int(r.image_index)
	scene_i := r.frame_index
	attachment_i := r.window_attachments.attachment_index(r.frame_index, image_i)
	// The view's pass scope sets the order. The scene pass still chooses its pipeline set and leave
	// layouts from the passes that follow it: an overlay samples the scene colour, SSAO samples its
	// depth, and otherwise the scene goes straight to present.
	for pass in view.scope.passes {
		match pass {
			.scene {
				if view.scope.has(.overlay) {
					pipelines := if r.options.pbr {
						r.world_pipeline_cache
					} else {
						r.pipeline_cache
					}
					// The scene pass renders into the scaled WindowScene target when HDR is on, so light
					// culling must build its tile grid in scene pixels; the shader indexes tiles with the
					// scene target's gl_FragCoord, not window pixels. Overlay draws still use r.width/r.height.
					scene_width := if r.options.hdr { r.window_scene.width } else { r.width }
					scene_height := if r.options.hdr { r.window_scene.height } else { r.height }
					r.record_world_draws(frame.cmd, mut frame, view, pipelines,
						r.sky_pipeline, scene_width, scene_height, defer_scene) or {
						view.active = false
						r.frame_active = false
						return err
					}
					r.frames[r.frame_index].recorder.end_pass()
					scene_color := if view.samples > 1 {
						r.window_scene.resolve_images[scene_i]
					} else {
						r.window_scene.images[scene_i]
					}
					soft_depth := r.soft_draws.len > 0 && r.window_scene.samples == 1
					// Soft particles and the non-PBR HDR AO pass sample the scene depth. The PBR AO
					// pass already ran before the scene from its own depth prepass.
					hdr_depth := if soft_depth || (r.ssao_window.active && r.options.hdr) {
						r.window_scene.depth_images[scene_i]
					} else {
						vulkan.Image(0)
					}
					depth_image := if r.options.depth {
						r.window_scene.depth_images[scene_i]
					} else {
						vulkan.Image(0)
					}
					r.frames[r.frame_index].recorder.leave_attachments(PassImages{
						color: scene_color
						depth: depth_image
					}, .shader_read_only_optimal, if hdr_depth != vulkan.Image(0) {
						.shader_read_only_optimal
					} else {
						.depth_stencil_attachment_optimal
					})
				} else {
					scene_pipelines := if r.options.pbr {
						r.world_pipeline_cache
					} else {
						r.pipeline_cache
					}
					if r.soft_draws.len > 0 && r.legacy_soft.sets.len > 0 {
						// Soft particles sample the scene depth, so the scene pass ends before they
						// draw. The 2D overlay then follows in its own colour-only pass. The scene
						// colour stays an attachment across all three passes; only access changes.
						r.record_world_draws(frame.cmd, mut frame, view, scene_pipelines,
							r.sky_pipeline, r.width, r.height, false) or {
							view.active = false
							r.frame_active = false
							return err
						}
						r.frames[r.frame_index].recorder.end_pass()
						depth_image := if r.options.depth {
							r.window_attachments.depth_images[attachment_i]
						} else {
							vulkan.Image(0)
						}
						r.frames[r.frame_index].recorder.leave_attachments(PassImages{
							color: r.swapchain.images[image_i]
							depth: depth_image
						}, .color_attachment_optimal, if depth_image != vulkan.Image(0) {
							.shader_read_only_optimal
						} else {
							.undefined
						})
						if depth_image != vulkan.Image(0) {
							r.frames[r.frame_index].recorder.sampled_depth_barrier(depth_image)
						}
						r.frames[r.frame_index].recorder.color_attachment_barrier(r.swapchain.images[image_i])
						r.frames[r.frame_index].recorder.begin_pass(DynamicAttachments{
							color_view:    r.swapchain.views[image_i]
							color_layout:  .color_attachment_optimal
							color_format:  r.swapchain.format
							color_samples: vulkan.sample_count_1_bit
							area:          vulkan.Rect2D{
								offset: vulkan.Offset2D{}
								extent: r.swapchain.extent
							}
							load_color:    true
						})!
						r.record_soft_draws(frame.cmd, frame, &r.legacy_soft, attachment_i)
						r.frames[r.frame_index].recorder.end_pass()
						r.frames[r.frame_index].recorder.color_attachment_barrier(r.swapchain.images[image_i])
						r.frames[r.frame_index].recorder.begin_pass(DynamicAttachments{
							color_view:    r.swapchain.views[image_i]
							color_layout:  .color_attachment_optimal
							color_format:  r.swapchain.format
							color_samples: vulkan.sample_count_1_bit
							area:          vulkan.Rect2D{
								offset: vulkan.Offset2D{}
								extent: r.swapchain.extent
							}
							load_color:    true
						})!
						r.record_overlay_draws(frame.cmd, frame, scene_pipelines, r.width, r.height)
						r.frames[r.frame_index].recorder.end_pass()
						r.frames[r.frame_index].recorder.leave_attachments(PassImages{
							color: r.swapchain.images[image_i]
						}, .present_src_khr, .undefined)
					} else {
						r.record_draws(frame.cmd, mut frame, view, scene_pipelines, r.sky_pipeline,
							r.width, r.height) or {
							view.active = false
							r.frame_active = false
							return err
						}
						r.frames[r.frame_index].recorder.end_pass()
						ssao_active := r.ssao_window.active
						final_layout := if ssao_active {
							vulkan.ImageLayout.color_attachment_optimal
						} else {
							vulkan.ImageLayout.present_src_khr
						}
						r.frames[r.frame_index].recorder.leave_attachments(PassImages{
							color: r.swapchain.images[image_i]
							depth: if r.options.depth {
								r.window_attachments.depth_images[attachment_i]
							} else {
								vulkan.Image(0)
							}
						}, final_layout, if ssao_active {
							vulkan.ImageLayout.shader_read_only_optimal
						} else {
							vulkan.ImageLayout.undefined
						})
					}
				}
				r.gpu_pass_end()
				if r.ssao_window.active && r.options.hdr && !r.options.pbr {
					// The non-PBR HDR tonemap samples AO, so its pass runs after the scene has
					// written current-frame depth. The scope's ssao entry is skipped below.
					r.gpu_pass_begin('ssao')
					r.record_window_ssao()!
					r.gpu_pass_end()
				}
			}
			.overlay {
				r.gpu_pass_begin(pass.name())
				r.record_window_overlay(frame) or {
					view.active = false
					r.frame_active = false
					return err
				}
				r.gpu_pass_end()
			}
			.ssao {
				if r.options.hdr {
					// The HDR AO pass is recorded with its own marker: at the start of
					// end_window_view for PBR (before the scene), and after the scene for the
					// non-PBR tonemap. The scope entry only names the order.
					continue
				}
				r.gpu_pass_begin(pass.name())
				r.record_window_ssao() or {
					view.active = false
					r.frame_active = false
					return err
				}
				r.gpu_pass_end()
			}
			.post {
				return error('end_window_view: a window view has no post pass')
			}
		}
	}
	if r.capture_pending {
		r.frames[r.frame_index].recorder.record_capture(r.swapchain.images[int(r.image_index)],
			r.capture_buffer.handle, r.width, r.height)
	}
	if r.batch_open {
		// end_frame finishes the command buffer, submits everything once and presents.
		r.batch_present = true
		r.frame_active = false
		view.active = false
		return
	}
	r.frames[r.frame_index].recorder.frame_end_timestamp()
	// Recording is done; the remainder is submit + present waiting.
	r.frame_meter.record_cpu()
	r.frames[r.frame_index].recorder.finish('') or {
		r.frame_active = false
		return err
	}

	r.frame_active = false
	view.active = false
	r.present_frame(frame, r.image_index)!
	r.frame_index = (r.frame_index + 1) % r.frames.len
	r.frame_meter.record_gpu(r.last_gpu_ms)
}

// set_clip_rect intersects following 2D batch draws (draw_rect, draw_triangle, draw_textured_quad and
// font glyphs) with a pixel rectangle measured from the top-left of the active view. The rectangle
// is clamped to the view's render area; a zero or negative width or height clips everything. A
// change splits the 2D batch so every run records its own scissor. The clip resets at the start of
// every view, and it applies only to batch draws recorded after this call.
pub fn (mut r Renderer) set_clip_rect(x int, y int, width int, height int) ! {
	r.check_owner_thread()
	if !r.frame_active {
		return error('set_clip_rect called outside begin_view/end_view')
	}
	mut area_width := int(r.width)
	mut area_height := int(r.height)
	if r.target_active {
		area_width = int(r.offscreen_width)
		area_height = int(r.offscreen_height)
	}
	if width <= 0 || height <= 0 {
		r.batch.set_clip(BatchClip{
			enabled: true
		})
		return
	}
	mut x0 := x
	if x0 < 0 {
		x0 = 0
	}
	mut y0 := y
	if y0 < 0 {
		y0 = 0
	}
	mut x1 := if i64(x) + i64(width) < i64(area_width) {
		int(i64(x) + i64(width))
	} else {
		area_width
	}
	mut y1 := if i64(y) + i64(height) < i64(area_height) {
		int(i64(y) + i64(height))
	} else {
		area_height
	}
	if x1 <= x0 || y1 <= y0 {
		r.batch.set_clip(BatchClip{
			enabled: true
		})
		return
	}
	r.batch.set_clip(BatchClip{
		enabled: true
		x:       x0
		y:       y0
		width:   x1 - x0
		height:  y1 - y0
	})
}

// clear_clip_rect restores the full render area for following 2D batch draws. The next view also
// starts with no clip.
pub fn (mut r Renderer) clear_clip_rect() ! {
	r.check_owner_thread()
	if !r.frame_active {
		return error('clear_clip_rect called outside begin_view/end_view')
	}
	r.batch.set_clip(BatchClip{})
}

// Pixels, origin top-left. 2D draws sample the active texture (white unless set_texture was called),
// ignore the depth buffer and act as an overlay over the frame's 3D draws.
pub fn (mut r Renderer) draw_rect(x f32, y f32, width f32, height f32, color [4]f32) ! {
	r.check_owner_thread()
	if !r.frame_active {
		return error('draw_rect called outside begin_view/end_view')
	}
	r.batch.rect(x, y, width, height, color)!
}

// Draws one rotated, tinted quad with a texture and an explicit blend mode through the 2D batch.
// centre_x and centre_y are in pixels; half_width and half_height are half extents. rotation is in
// radians and turns clockwise, because screen y points down. uv is (u0, v0, u1, v1); the full image
// is (0, 0, 1, 1). Draw order is preserved with draw_rect and draw_triangle, so a caller can paint a
// background and then layer additive or multiply particles over it in the same frame.
//
// The quad is four vertices and six indices, so a field of textured quads stays one draw per texture
// and blend run. Use .alpha for normal translucency, .additive for light, .multiply for a shadow or
// decal that darkens what is behind it, and .screen for soft projected light.
pub fn (mut r Renderer) draw_textured_quad(texture &Texture, centre_x f32, centre_y f32,
	half_width f32, half_height f32, rotation f32, uv [4]f32, color [4]f32, blend BlendMode) ! {
	r.check_owner_thread()
	if !r.frame_active {
		return error('draw_textured_quad called outside begin_view/end_view')
	}
	if texture.destroyed {
		return error('draw_textured_quad: texture was destroyed')
	}
	if !r.resources.valid(texture.token(), .texture) {
		return error('draw_textured_quad: texture handle is stale')
	}
	if half_width <= 0.0 || half_height <= 0.0 {
		return error('draw_textured_quad needs positive half extents')
	}
	r.active_descriptor = texture.descriptor
	r.batch.use_descriptor(texture.descriptor)
	r.batch.quad_uv(centre_x, centre_y, half_width, half_height, rotation, uv[0], uv[1],
		uv[2], uv[3], color, blend)
}

// Draws one rotated quad that samples a signed-distance field texture, such as a dynamic font
// atlas. It uses the same 2D batch and draw order as draw_textured_quad, but the fragment shader
// turns the stored distance into antialiased coverage with screen-space derivatives. This keeps
// glyph edges one pixel wide and sharp at any runtime scale without rebaking the atlas.
pub fn (mut r Renderer) draw_sdf_quad(texture &Texture, centre_x f32, centre_y f32,
	half_width f32, half_height f32, rotation f32, uv [4]f32, color [4]f32) ! {
	r.check_owner_thread()
	if !r.frame_active {
		return error('draw_sdf_quad called outside begin_view/end_view')
	}
	if texture.destroyed {
		return error('draw_sdf_quad: texture was destroyed')
	}
	if !r.resources.valid(texture.token(), .texture) {
		return error('draw_sdf_quad: texture handle is stale')
	}
	if half_width <= 0.0 || half_height <= 0.0 {
		return error('draw_sdf_quad needs positive half extents')
	}
	r.active_descriptor = texture.descriptor
	r.batch.use_descriptor(texture.descriptor)
	r.batch.sdf_quad_uv(centre_x, centre_y, half_width, half_height, rotation, uv[0], uv[1],
		uv[2], uv[3], color)
}

// Draws a device-owned shared texture into the 2D overlay. The texture is created on the public
// Device, so several renderers on that device can sample the same image and descriptor set.
pub fn (mut r Renderer) draw_shared_texture(texture &SharedTexture, x f32, y f32, width f32,
	height f32, color [4]f32) ! {
	r.check_owner_thread()
	if !r.frame_active {
		return error('draw_shared_texture called outside begin_view/end_view')
	}
	if texture.kind != .vulkan {
		return error('draw_shared_texture needs a Vulkan texture')
	}
	dev := r.device_ref or { return error('draw_shared_texture needs a device-owned renderer') }
	if texture.owner != dev {
		return error('draw_shared_texture: texture belongs to another device')
	}
	if texture.destroyed {
		return error('draw_shared_texture: texture was destroyed')
	}
	r.batch.use_descriptor(texture.texture.descriptor)
	r.batch.rect_uv(x, y, width, height, 0, 0, 1, 1, color)!
}

// draw_triangle queues a 2D triangle in the frame's overlay batch. Coordinates are pixels with the
// origin at the top-left.
pub fn (mut r Renderer) draw_triangle(x1 f32, y1 f32, x2 f32, y2 f32, x3 f32, y3 f32,
	color [4]f32) ! {
	r.check_owner_thread()
	if !r.frame_active {
		return error('draw_triangle called outside begin_view/end_view')
	}
	r.batch.triangle(x1, y1, x2, y2, x3, y3, color)!
}

// draw_triangle_blend queues a 2D triangle with an explicit blend mode. Use .multiply for shadow
// geometry: unlike alpha, it can only darken the frame, so a shadow never brightens a black floor.
// Multiply and screen expect premultiplied colour; the 2D shader does that for these modes.
pub fn (mut r Renderer) draw_triangle_blend(x1 f32, y1 f32, x2 f32, y2 f32, x3 f32, y3 f32,
	color [4]f32, blend BlendMode) ! {
	r.check_owner_thread()
	if !r.frame_active {
		return error('draw_triangle_blend called outside begin_view/end_view')
	}
	r.batch.triangle_blend(x1, y1, x2, y2, x3, y3, color, blend)!
}

// Draws a mesh with the white texture, i.e. vertex colours only. See draw_mesh_textured for the full
// contract (winding, opacity, per-frame upload).
pub fn (mut r Renderer) draw_mesh(mesh Mesh, mvp Mat4) ! {
	r.add_mesh(mesh, mvp, r.white.descriptor)!
}

// Draws a mesh through mvp (model-view-projection, see the mathx module) with texture sampled by uv,
// depth-tested and depth-written against the other 3D draws in the frame.
//
// Winding: triangles must be counter-clockwise seen from outside the surface. The 3D pipeline culls
// back faces, and Vulkan's framebuffer-area test makes counter-clockwise the front face under the
// y-flipping projection, so a reversed face disappears instead of covering the object.
//
// Meshes are opaque: the 3D pipeline does not blend, so colour alpha is ignored. Indices are checked
// against the vertex count on every call, and the mesh is re-uploaded per call, so prefer fewer large
// draws over many small ones.
pub fn (mut r Renderer) draw_mesh_textured(mesh Mesh, mvp Mat4, texture &Texture) ! {
	r.check_owner_thread()
	if texture.destroyed {
		return error('draw_mesh_textured: texture was destroyed')
	}
	r.add_mesh(mesh, mvp, texture.descriptor)!
}

// Draws an alpha-blended 3D mesh. depth is the camera distance (larger = farther); the renderer sorts
// these draws back to front and records them after the opaque meshes, so alpha layers correctly. They
// test against opaque depth but write none; vertex alpha (and texture alpha) drive the blend.
pub fn (mut r Renderer) draw_mesh_transparent(mesh Mesh, mvp Mat4, depth f32) ! {
	r.add_transparent_mesh(mesh, mvp, depth, r.white.descriptor, .alpha)!
}

// draw_mesh_transparent with an explicit blend mode. The draw keeps the transparent depth state
// (test against opaque geometry, write no depth) and is sorted with the other transparent draws by
// depth, so alpha, additive, multiply and screen surfaces can share one scene.
pub fn (mut r Renderer) draw_mesh_transparent_blend(mesh Mesh, mvp Mat4, depth f32,
	blend BlendMode) ! {
	r.add_transparent_mesh(mesh, mvp, depth, r.white.descriptor, blend)!
}

// draw_mesh_transparent with a texture sampled by uv.
pub fn (mut r Renderer) draw_mesh_transparent_textured(mesh Mesh, mvp Mat4, depth f32,
	texture &Texture) ! {
	r.check_owner_thread()
	if texture.destroyed {
		return error('draw_mesh_transparent_textured: texture was destroyed')
	}
	r.add_transparent_mesh(mesh, mvp, depth, texture.descriptor, .alpha)!
}

// draw_mesh_transparent_textured with an explicit blend mode. This is the path behind textured 3D
// billboards, so a particle texture can add, multiply or screen against the scene.
pub fn (mut r Renderer) draw_mesh_transparent_textured_blend(mesh Mesh, mvp Mat4, depth f32,
	texture &Texture, blend BlendMode) ! {
	r.check_owner_thread()
	if texture.destroyed {
		return error('draw_mesh_transparent_textured_blend: texture was destroyed')
	}
	r.add_transparent_mesh(mesh, mvp, depth, texture.descriptor, blend)!
}

// draw_mesh_transparent_textured_soft_blend draws a textured transparent mesh that fades where it
// meets opaque geometry. On the single-sample HDR window path the draw is deferred to a pass after
// the scene, where it samples the scene depth. Other paths (targets, MSAA window scenes, orthographic
// callers) fall back to the ordinary transparent draw, so the mesh is never lost.
pub fn (mut r Renderer) draw_mesh_transparent_textured_soft_blend(mesh Mesh, mvp Mat4, depth f32,
	texture &Texture, blend BlendMode, near f32, far f32, soft_distance f32) ! {
	r.check_owner_thread()
	if texture.destroyed {
		return error('draw_mesh_transparent_textured_soft_blend: texture was destroyed')
	}
	if near <= 0.0 || far <= near || soft_distance <= 0.0 {
		return error('soft particles need 0 < near < far and a positive soft distance')
	}
	r.add_soft_transparent_mesh(mesh, mvp, depth, texture.descriptor, blend, near, far,
		soft_distance)!
}

// Draws one mesh once per instance: the geometry is uploaded a single time, the model matrices and
// colour tints travel in the frame's instance buffer, and the whole set is one instanced draw_indexed.
// view_projection is projection * view (see the mathx module); every Instance.transform is the model.
pub fn (mut r Renderer) draw_mesh_instanced(mesh Mesh, view_projection Mat4,
	instances []Instance) ! {
	r.check_owner_thread()
	if !r.frame_active {
		return error('draw_mesh_instanced called outside begin_view/end_view')
	}
	if instances.len == 0 {
		return error('draw_mesh_instanced needs at least one instance')
	}
	validate_mesh(mesh)!
	r.frame_stats.uploaded_bytes += mesh.vertices.len * int(sizeof(Vertex)) +
		mesh.indices.len * int(sizeof(u32)) + instances.len * int(sizeof(Instance))
	base, first_index := r.append_mesh(mesh)
	first_instance := u32(r.instances.len)
	for instance in instances {
		r.instances << instance
	}
	r.instanced_draws << InstancedDraw{
		first_index:     first_index
		index_count:     u32(mesh.indices.len)
		vertex_base:     base
		first_instance:  first_instance
		instance_count:  u32(instances.len)
		view_projection: view_projection
	}
}

// validate_mesh rejects empty meshes, non-triangle index counts and indices outside the vertex array
// before any geometry is uploaded.
fn validate_mesh(mesh Mesh) ! {
	if mesh.vertices.len == 0 || mesh.indices.len == 0 {
		return error('draw_mesh needs vertices and indices')
	}
	if mesh.indices.len % 3 != 0 {
		return error('mesh index count ${mesh.indices.len} is not a multiple of 3')
	}
	for index in mesh.indices {
		if int(index) >= mesh.vertices.len {
			return error('mesh index ${index} is outside ${mesh.vertices.len} vertices')
		}
	}
}

// Copies the mesh into the frame's shared arrays and returns (vertex base, first index).
fn (mut r Renderer) append_mesh(mesh Mesh) (u32, u32) {
	base := u32(r.mesh_vertices.len)
	first_index := u32(r.mesh_indices.len)
	for vertex in mesh.vertices {
		r.mesh_vertices << vertex
	}
	// Indices stay relative to this mesh; the draw's vertexOffset applies the base exactly once.
	for index in mesh.indices {
		r.mesh_indices << index
	}
	return base, first_index
}

// add_mesh validates an opaque mesh, appends it to the frame's upload arrays and queues its draw.
// The caller supplies the texture descriptor and model-view-projection matrix.
fn (mut r Renderer) add_mesh(mesh Mesh, mvp Mat4, descriptor vulkan.DescriptorSet) ! {
	r.check_owner_thread()
	if !r.frame_active {
		return error('draw_mesh called outside begin_view/end_view')
	}
	validate_mesh(mesh)!
	r.frame_stats.uploaded_bytes += mesh.vertices.len * int(sizeof(Vertex)) +
		mesh.indices.len * int(sizeof(u32))
	base, first_index := r.append_mesh(mesh)
	r.mesh_draws << MeshDraw{
		first_index: first_index
		index_count: u32(mesh.indices.len)
		vertex_base: base
		mvp:         mvp
		descriptor:  descriptor
	}
}

// add_transparent_mesh queues an alpha-blended mesh with a depth key. Draws are sorted back to front
// before recording so overlapping transparent surfaces composite correctly.
fn (mut r Renderer) add_transparent_mesh(mesh Mesh, mvp Mat4, depth f32,
	descriptor vulkan.DescriptorSet, blend BlendMode) ! {
	r.check_owner_thread()
	if !r.frame_active {
		return error('draw_mesh_transparent called outside begin_view/end_view')
	}
	validate_mesh(mesh)!
	r.frame_stats.uploaded_bytes += mesh.vertices.len * int(sizeof(Vertex)) +
		mesh.indices.len * int(sizeof(u32))
	base, first_index := r.append_mesh(mesh)
	r.transparent_draws << MeshDraw{
		first_index: first_index
		index_count: u32(mesh.indices.len)
		vertex_base: base
		mvp:         mvp
		descriptor:  descriptor
		depth:       depth
		blend:       blend
	}
}

// add_soft_transparent_mesh queues a soft particle batch. The window scene exists only on the HDR
// window path, so every other path takes the ordinary transparent list and keeps the old look.
fn (mut r Renderer) add_soft_transparent_mesh(mesh Mesh, mvp Mat4, depth f32,
	descriptor vulkan.DescriptorSet, blend BlendMode, near f32, far f32, soft_distance f32) ! {
	r.check_owner_thread()
	if !r.frame_active {
		return error('draw_mesh_transparent_textured_soft_blend called outside begin_view/end_view')
	}
	validate_mesh(mesh)!
	r.frame_stats.uploaded_bytes += mesh.vertices.len * int(sizeof(Vertex)) +
		mesh.indices.len * int(sizeof(u32))
	base, first_index := r.append_mesh(mesh)
	draw := MeshDraw{
		first_index:   first_index
		index_count:   u32(mesh.indices.len)
		vertex_base:   base
		mvp:           mvp
		descriptor:    descriptor
		depth:         depth
		blend:         blend
		soft:          true
		soft_near:     near
		soft_far:      far
		soft_distance: soft_distance
	}
	mut soft_active := false
	if !r.target_active && !r.ssao_window.active {
		if r.options.hdr {
			soft_active = r.window_scene.samples == 1 && r.window_scene.soft.sets.len > 0
		} else {
			r.ensure_legacy_soft()
			soft_active = r.legacy_soft.sets.len > 0
		}
	}
	if soft_active {
		r.soft_draws << draw
	} else {
		r.transparent_draws << draw
	}
}

// ensure_legacy_soft builds the legacy window's soft pass on first use. A 2D window never pays for
// four pipelines it does not draw, and a driver that rejects the depth pass falls back to hard cards
// instead of failing renderer creation.
fn (mut r Renderer) ensure_legacy_soft() {
	if r.legacy_soft.sets.len > 0 || r.legacy_soft.failed {
		return
	}
	if !r.options.depth || r.options.hdr || r.swapchain.samples != 1
		|| r.window_attachments.depth_views.len == 0 {
		return
	}
	soft := create_soft_particles(r.device, r.descriptor_pool, r.swapchain.format,
		r.descriptor_layout, r.window_attachments.depth_views, r.swapchain.pass) or {
		r.legacy_soft.failed = true
		debug_log('legacy pass unavailable: ${err}')
		return
	}
	r.legacy_soft = soft
}

// Counters for the frame most recently begun. Cached MeshHandle draws report no uploaded bytes.
pub fn (r &Renderer) stats() FrameStats {
	return r.frame_stats
}

// GPU time of the previous window frame in milliseconds, or -1 when the device exposes no timestamps.
pub fn (r &Renderer) gpu_time_ms() f32 {
	return r.last_gpu_ms
}

// GPU time of the scene phase in the last completed frame, in milliseconds, or -1 when the device
// exposes no timestamps or the frame recorded no scene pass. The scene phase holds the world and PBR
// draws, so a lighting benchmark reports this number instead of the whole frame. Like gpu_time_ms, it
// describes the frame that already finished, so reading it never stalls the current frame.
pub fn (r &Renderer) gpu_scene_ms() f32 {
	for timing in r.last_pass_timings {
		if timing.name == 'scene' {
			return timing.gpu_ms
		}
	}
	return -1
}

// Immutable feature report sampled at creation time. Callers can use it to choose between optional
// paths without importing Vulkan or querying an extension themselves.
pub fn (r &Renderer) caps() Caps {
	return r.caps
}

// light_capacity_limit reports the current SceneLights storage capacity: the largest slot capacity
// across the renderer's frame slots, starting at initial_light_capacity and doubling on demand.
fn (r &Renderer) light_capacity_limit() int {
	mut capacity := initial_light_capacity
	for frame in r.frames {
		for slot in frame.scenes {
			if slot.light_capacity > capacity {
				capacity = slot.light_capacity
			}
		}
	}
	return capacity
}

// Recorder capacities and reported budgets. Caps reports device/surface capabilities; this reports
// policy. Every field is a current capacity that grows on demand: geometry buffers grow per frame,
// the SceneLights buffer grows with the light list, and the descriptor budgets double as live
// textures and materials pass the reported size. Read limits() again after a heavy frame or after
// creating more resources to see the new capacity.
pub fn (r &Renderer) limits() FrameLimits {
	return FrameLimits{
		grows_on_demand:      true
		max_vertices:         r.geometry.vertices
		max_indices:          r.geometry.indices
		max_instances:        r.geometry.instances
		max_lights:           r.light_capacity_limit()
		material_descriptors: grow_capacity(initial_material_capacity, r.material_count)
		texture_descriptors:  grow_capacity(descriptor_set_capacity, r.texture_count)
	}
}

// Returns the recorded binding contract for a built-in pipeline variant.
pub fn (r &Renderer) pipeline_reflection(kind PipelineKind) ?PipelineReflection {
	return pipeline_reflection(kind)
}

// build_caps collects the device and swapchain capabilities the public Caps report exposes at
// renderer creation.
fn build_caps(device &GpuDevice, swapchain &Swapchain) Caps {
	return Caps{
		device_name:            device_name(device)
		api_version:            device_api_version(device)
		device_type:            device_type_name(device)
		sample_counts:          supported_sample_counts(device)
		present_modes:          swapchain.present_modes.clone()
		timestamp_supported:    device.timestamp_valid_bits > 0
		multi_draw_indirect:    device.multi_draw_indirect
		draw_indirect_count:    device.draw_indirect_count
		texture_compression_bc: device.texture_compression_bc
		debug_utils:            device.debug_utils
		pipeline_cache_bytes:   device.pipeline_cache_bytes
		swapchain_capture:      swapchain.capture_supported
	}
}

// Creates an RGBA8 texture from width*height*4 bytes, top row first. The default is linear filtering,
// clamp-to-edge and no mipmaps; use create_texture_with_options for pixel-art or tiled textures.
pub fn (mut r Renderer) create_texture(width u32, height u32, rgba []u8) !Texture {
	return r.create_texture_with_options(width, height, rgba, TextureOptions{})
}

// create_texture_with_options creates a tracked texture with an explicit format, filtering, address
// mode and mipmap policy. It rejects creation after device loss or renderer destruction.
pub fn (mut r Renderer) create_texture_with_options(width u32, height u32, rgba []u8,
	options TextureOptions) !Texture {
	return r.create_texture_from_pixels(width, height, rgba.data, rgba.len, options)
}

// create_texture_from_pixels is the shared upload entry for slices and decoded image buffers. It
// avoids making an RGBA slice copy when the pixels already live in decoded image memory.
fn (mut r Renderer) create_texture_from_pixels(width u32, height u32, pixels voidptr,
	byte_count int, options TextureOptions) !Texture {
	r.check_owner_thread()
	if r.lost {
		return error('create_texture called after device loss')
	}
	if r.destroyed {
		return error('create_texture called after destroy')
	}
	mut texture := create_texture_with_options(r.device, r.descriptor_layout,
		r.command_pool, mut r.staging, width, height, pixels, byte_count, options, true)!
	r.track_texture(mut texture)
	return texture
}

// Replaces the pixels of an owned texture. Recreating the image would invalidate descriptor sets held
// by earlier frames, so the existing image is reused and returned to shader-read layout. The source
// must have the same dimensions as the original texture.
pub fn (mut r Renderer) update_texture(mut texture Texture, rgba []u8) ! {
	r.check_owner_thread()
	if r.destroyed {
		return error('update_texture called after destroy')
	}
	if !texture.owned {
		return error('update_texture: render-target textures are read-only')
	}
	if texture.destroyed {
		return error('update_texture: texture was destroyed')
	}
	if texture_format_is_compressed(texture.format) {
		return error('update_texture: compressed textures are immutable; reload the KTX2')
	}
	if !r.resources.valid(texture.token(), .texture) {
		return error('update_texture: texture handle is stale')
	}
	r.check_not_recording('update_texture')!
	expected := texture_expected_bytes(texture.format, texture.width, texture.height)
	if rgba.len != int(expected) {
		return error('update_texture: expected ${expected} bytes for ${texture.format}, got ${rgba.len}')
	}
	debug_log('updating ${texture.width}x${texture.height} format=${texture.format} bytes=${rgba.len}')
	upload_texture_pixels(r.device, r.command_pool, mut r.staging, texture.image, texture.width,
		texture.height, texture.format, texture.mip_levels, rgba.data, u64(rgba.len),
		.shader_read_only_optimal)!
}

// set_white_texture binds the renderer's 1x1 white texture for the 2D batch. Use it before an
// untextured rectangle or triangle that follows text or a textured draw.
pub fn (mut r Renderer) set_white_texture() {
	r.check_owner_thread()
	r.active_descriptor = r.white.descriptor
	r.batch.use_descriptor(r.white.descriptor)
}

// 2D draws sample this texture until set_texture is called again or the next frame begins. The texture
// must stay alive until the frames that bound it have finished; destroy_texture waits for that.
pub fn (mut r Renderer) set_texture(texture &Texture) ! {
	r.check_owner_thread()
	if texture.destroyed {
		return error('set_texture: texture was destroyed')
	}
	if !r.resources.valid(texture.token(), .texture) {
		return error('set_texture: texture handle is stale')
	}
	r.active_descriptor = texture.descriptor
	r.batch.use_descriptor(texture.descriptor)
}

// Waits for the GPU, then frees the image, view, sampler and descriptor set (returning the set to the
// pool). Call it outside begin_view/end_view: a texture bound by a recording frame cannot be freed
// until that frame is submitted and finished.
pub fn (mut r Renderer) destroy_texture(mut texture Texture) ! {
	r.check_owner_thread()
	if r.destroyed || texture.destroyed {
		return
	}
	r.check_not_recording('destroy_texture')!
	if !r.resources.valid(texture.token(), .texture) {
		return error('destroy_texture: texture handle is stale')
	}
	uses := r.texture_use_count(texture)
	if uses > 0 {
		return error('destroy_texture: texture is still referenced by ${uses} material(s)')
	}
	r.device.wait_idle()!
	texture.destroy(r.device)
	r.resources.release(texture.token(), .texture)
	if r.texture_count > 0 {
		r.texture_count--
	}
	texture.destroyed = true
}

// Exposes staging allocation counters for tests and diagnostics. It never exposes Vulkan handles.
pub fn (r &Renderer) staging_stats() StagingStats {
	return r.staging.stats()
}

// Asks the next end_view to copy its colour attachment out. Call capture() afterwards; the pixels
// arrive as RGBA8, origin top-left, one row per width.
pub fn (mut r Renderer) request_capture() ! {
	r.check_owner_thread()
	if !r.has_swapchain() || !r.swapchain.capture_supported {
		return error('this swapchain cannot be captured: its images lack transfer-source usage')
	}
	r.create_capture_buffer()!
	r.capture_pending = true
}

// capture returns the last requested swapchain frame as tightly packed RGBA8 pixels. It waits for the
// GPU, converts BGRA when needed and writes the test capture file when the environment asks for one.
pub fn (mut r Renderer) capture() ![]u8 {
	r.check_owner_thread()
	if !r.capture_ready {
		return error('capture() needs a recorded frame after request_capture()')
	}
	if r.swapchain.format !in [vulkan.Format.r_8g8_b_8a8_unorm, .r_8g8_b_8a8_srgb, .b_8g8_r_8a8_unorm,
		.b_8g8_r_8a8_srgb] {
		return error('capture() does not support swapchain format ${r.swapchain.format}')
	}
	r.device.wait_idle()!
	size := int(r.width * r.height * 4)
	mut pixels := []u8{len: size}
	unsafe {
		vmemcpy(pixels.data, r.capture_buffer.mapped, size)
	}
	r.capture_ready = false
	if r.swapchain.format == .b_8g8_r_8a8_srgb || r.swapchain.format == .b_8g8_r_8a8_unorm {
		for i := 0; i < size; i += 4 {
			pixels[i], pixels[i + 2] = pixels[i + 2], pixels[i]
		}
	}
	write_test_capture(pixels, int(r.width), int(r.height), r.frame_stats.draw_calls)
	return pixels
}

// Waits for all submitted GPU work. Use it before releasing resources that a frame may still be
// reading, such as RenderGraph transient slices.
pub fn (mut r Renderer) wait_idle() ! {
	r.check_owner_thread()
	if r.destroyed {
		return error('wait_idle called after destroy')
	}
	r.device.wait_idle()!
}

// destroy releases the renderer's GPU resources and frame slots, waits for the device and destroys
// its hidden Device when it owns one. It is idempotent and remains safe after device loss.
pub fn (mut r Renderer) destroy() {
	r.check_owner_thread()
	if r.destroyed {
		return
	}
	debug_log('destroy · ${r.width}x${r.height} · ${r.caps.device_name}')
	r.destroyed = true
	if surface := r.surface_ref {
		if surface.renderer == r {
			unsafe {
				surface.renderer = unsafe { nil }
			}
		}
	}
	// A batch left open never submits; destroy_frame_group resets and releases its Device-owned
	// command buffers. Any Frame that still refers to this renderer fails safely at begin/end.
	r.batch_open = false
	if r.device.handle != vulkan.null_device() {
		r.device.wait_idle() or {}
		r.device.clear_classic_framebuffers()
		r.release_pending_submits()
	}
	r.close_async_uploads()
	r.close_stream()
	if dev := r.device_ref {
		unsafe {
			dev.destroy_frame_group(r.frame_group)
		}
	}
	r.frames = []FrameSlot{}
	r.frame_group = -1
	r.reap_retired_buffers()
	r.staging.destroy(r.device)
	r.white.destroy(r.device)
	r.default_shadow.destroy(r.device)
	r.pbr_flat_normal.destroy(r.device)
	r.pbr_black.destroy(r.device)
	r.pbr_neutral_orm.destroy(r.device)
	for _, mut environment in r.environments {
		environment.destroy(r.device)
	}
	r.environments.clear()
	for _, mut volume in r.gi_volumes {
		volume.destroy(r.device)
	}
	r.gi_volumes.clear()
	r.default_environment_prefiltered.destroy(r.device)
	r.default_environment_brdf.destroy(r.device)
	r.default_gi_params.destroy(r.device)
	r.default_gi_probe_maps.destroy(r.device)
	r.default_gi_probe_meta.destroy(r.device)
	r.destroy_pbr_pipelines()
	if r.pbr_vertex_module != vulkan.ShaderModule(0) {
		vulkan.destroy_shader_module(r.device.handle, r.pbr_vertex_module, unsafe { nil })
	}
	if r.pbr_default_fragment_module != vulkan.ShaderModule(0) {
		vulkan.destroy_shader_module(r.device.handle, r.pbr_default_fragment_module, unsafe {
			nil
		})
	}
	if r.pbr_lean_fragment_module != vulkan.ShaderModule(0) {
		vulkan.destroy_shader_module(r.device.handle, r.pbr_lean_fragment_module, unsafe {
			nil
		})
	}
	if r.pbr_mobile_fragment_module != vulkan.ShaderModule(0) {
		vulkan.destroy_shader_module(r.device.handle, r.pbr_mobile_fragment_module, unsafe {
			nil
		})
	}
	if r.pbr_mobile_opaque_fragment_module != vulkan.ShaderModule(0) {
		vulkan.destroy_shader_module(r.device.handle, r.pbr_mobile_opaque_fragment_module,
			unsafe { nil })
	}
	if r.pbr_instanced_vertex_module != vulkan.ShaderModule(0) {
		vulkan.destroy_shader_module(r.device.handle, r.pbr_instanced_vertex_module, unsafe {
			nil
		})
	}
	if r.pbr_depth_fragment_module != vulkan.ShaderModule(0) {
		vulkan.destroy_shader_module(r.device.handle, r.pbr_depth_fragment_module, unsafe {
			nil
		})
	}
	for _, module in r.material_shader_modules {
		if module != vulkan.ShaderModule(0) {
			vulkan.destroy_shader_module(r.device.handle, module, unsafe { nil })
		}
	}
	r.material_shader_modules.clear()
	r.sprite_materials.clear()
	if r.capture_buffer.handle != vulkan.Buffer(0) {
		r.capture_buffer.destroy(r.device)
	}
	r.sky_pipeline.destroy(r.device)
	r.pipeline_cache.destroy(r.device)
	r.world_pipeline_cache.destroy(r.device)
	r.window_scene.destroy(r.device, r.descriptor_pool)
	r.legacy_soft.destroy(r.device, r.descriptor_pool)
	r.ssao_window.destroy(r.device)
	r.window_attachments.destroy(r.device)
	// The swapchain is owned by the Surface and released by Device.destroy.
	if r.command_pool != vulkan.CommandPool(0) {
		vulkan.destroy_command_pool(r.device.handle, r.command_pool, unsafe { nil })
	}
	if r.descriptor_pool != vulkan.DescriptorPool(0) {
		vulkan.destroy_descriptor_pool(r.device.handle, r.descriptor_pool, unsafe { nil })
	}
	if r.descriptor_layout != vulkan.DescriptorSetLayout(0) {
		vulkan.destroy_descriptor_set_layout(r.device.handle, r.descriptor_layout, unsafe { nil })
	}
	if r.scene_layout != vulkan.DescriptorSetLayout(0) {
		vulkan.destroy_descriptor_set_layout(r.device.handle, r.scene_layout, unsafe { nil })
	}
	if r.pbr_material_layout != vulkan.DescriptorSetLayout(0) {
		vulkan.destroy_descriptor_set_layout(r.device.handle, r.pbr_material_layout, unsafe {
			nil
		})
	}
	if r.environment_layout != vulkan.DescriptorSetLayout(0) {
		vulkan.destroy_descriptor_set_layout(r.device.handle, r.environment_layout, unsafe {
			nil
		})
	}
	if r.gi_layout != vulkan.DescriptorSetLayout(0) {
		vulkan.destroy_descriptor_set_layout(r.device.handle, r.gi_layout, unsafe { nil })
	}
	if r.compute_layout != vulkan.DescriptorSetLayout(0) {
		vulkan.destroy_descriptor_set_layout(r.device.handle, r.compute_layout, unsafe { nil })
	}
	if r.cull_layout != vulkan.DescriptorSetLayout(0) {
		vulkan.destroy_descriptor_set_layout(r.device.handle, r.cull_layout, unsafe { nil })
	}
	if r.device_ref == nil && r.surface != vulkan.SurfaceKHR(0)
		&& r.device.instance != vulkan.null_instance() {
		if provider := r.surface_provider {
			provider.destroy_surface(r.device.instance, r.surface)
		} else {
			vulkan.destroy_surface_khr(r.device.instance, r.surface, unsafe { nil })
		}
	}
	if r.allocator != unsafe { nil } {
		r.buffer_allocator().destroy(r.device)
	}
	if dev := r.device_ref {
		unsafe {
			if dev.renderers > 0 {
				dev.renderers--
			}
		}
		if r.owns_device {
			unsafe {
				dev.destroy() or { debug_log('failed to destroy owned Device: ${err}') }
			}
		}
	} else {
		r.device.destroy()
	}
	r.resources = ResourceRegistry{}
}

// create_descriptor_layout creates the one-sampler texture layout shared by draw, lit and compute
// paths.
fn create_descriptor_layout(device &GpuDevice) !vulkan.DescriptorSetLayout {
	binding := vulkan.DescriptorSetLayoutBinding{
		binding:          0
		descriptor_type:  .combined_image_sampler
		descriptor_count: 1
		stage_flags:      vulkan.shader_stage_fragment_bit | vulkan.shader_stage_compute_bit
	}
	ci := vulkan.DescriptorSetLayoutCreateInfo{
		s_type:        .descriptor_set_layout_create_info
		binding_count: 1
		p_bindings:    &binding
	}
	return device.create_descriptor_set_layout(ci, '')
}

// create_descriptor_pool creates the renderer's main descriptor pool for internal scene, window and
// transient bake sets. Scene sets use two storage descriptors each, so the storage budget covers the
// full set count.
fn create_descriptor_pool(device &GpuDevice) !vulkan.DescriptorPool {
	sizes := [
		vulkan.DescriptorPoolSize{
			type_:            .combined_image_sampler
			descriptor_count: descriptor_set_capacity
		},
		vulkan.DescriptorPoolSize{
			type_:            .uniform_buffer
			descriptor_count: descriptor_set_capacity
		},
		vulkan.DescriptorPoolSize{
			type_:            .storage_buffer
			descriptor_count: descriptor_set_capacity * 2
		},
	]
	ci := vulkan.DescriptorPoolCreateInfo{
		s_type:          .descriptor_pool_create_info
		flags:           vulkan.descriptor_pool_create_free_descriptor_set_bit
		max_sets:        descriptor_set_capacity
		pool_size_count: u32(sizes.len)
		p_pool_sizes:    unsafe { &sizes[0] }
	}
	return device.create_descriptor_pool(ci, '')
}

// Pixels to NDC: x = 2x/w - 1, y = 2y/h - 1 (Vulkan's y axis already points down).
fn ortho_matrix(width u32, height u32) Mat4 {
	w := f32(width)
	h := f32(height)
	return [
		[f32(2) / w, 0, 0, -1]!,
		[0, f32(2) / h, 0, -1]!,
		[0, 0, 1, 0]!,
		[0, 0, 0, 1]!,
	]!
}
