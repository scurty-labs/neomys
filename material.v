module neomys

import math
import neomys.vulkan

// Material ABI and lifetime. A material description is plain data; textures and shaders are
// non-owning leases locked for as long as the material exists. The material owns its uniform buffer,
// descriptor set and neutral-map bindings.

// MaterialAlphaMode selects how a PBR material handles alpha: opaque ignores it, mask discards
// fragments below alpha_cutoff, and blend draws the material in the blended pass.
pub enum MaterialAlphaMode {
	opaque
	mask
	blend
}

// Per-map UV selection and KHR_texture_transform values. The standard PBR shader samples the chosen
// TEXCOORD set and applies uv' = rotate(uv * scale) + offset, matching the extension's matrix order.
pub struct TextureTransform {
pub mut:
	uv_set   u8
	offset   [2]f32
	rotation f32
	scale    [2]f32 = [f32(1), 1]!
}

const identity_texture_transform = TextureTransform{
	scale: [f32(1), 1]!
}

// MaterialDesc is the plain-data description of a PBR material: colour and scalar factors,
// optional texture leases, texture transforms, alpha settings and an optional fragment shader.
pub struct MaterialDesc {
pub mut:
	base_color            [4]f32 = [f32(1), 1, 1, 1]!
	base_color_map        ?TextureHandle
	base_color_transform  TextureTransform = identity_texture_transform
	metallic              f32              = 0.0
	roughness             f32              = 1.0
	metal_rough_map       ?TextureHandle // glTF: G = roughness, B = metallic
	metal_rough_transform TextureTransform = identity_texture_transform
	normal_map            ?TextureHandle
	normal_scale          f32              = 1.0
	normal_transform      TextureTransform = identity_texture_transform
	occlusion_map         ?TextureHandle
	occlusion_strength    f32              = 1.0
	occlusion_transform   TextureTransform = identity_texture_transform
	emissive              [3]f32           = [f32(0), 0, 0]!
	emissive_strength     f32              = 1.0
	emissive_map          ?TextureHandle
	emissive_transform    TextureTransform = identity_texture_transform
	// KHR_materials_transmission: 0 is opaque, 1 is fully transmissive. Values above 0 select the
	// blended PBR pipeline; the glass is alpha-blended over the opaque pass.
	transmission f32 = 0.0
	// KHR_materials_ior: dielectric index of refraction, used for the specular F0.
	ior f32 = 1.5
	// KHR_materials_clearcoat: dielectric coat layer and its optional maps.
	clearcoat                     f32 = 0.0
	clearcoat_roughness           f32 = 0.0
	clearcoat_map                 ?TextureHandle
	clearcoat_transform           TextureTransform = identity_texture_transform
	clearcoat_roughness_map       ?TextureHandle
	clearcoat_roughness_transform TextureTransform = identity_texture_transform
	clearcoat_normal_map          ?TextureHandle
	clearcoat_normal_scale        f32               = 1.0
	clearcoat_normal_transform    TextureTransform  = identity_texture_transform
	alpha_mode                    MaterialAlphaMode = .opaque
	alpha_cutoff                  f32               = 0.5
	double_sided                  bool
	// front_face_cull rasterizes only back faces. Mobile outline glow shells use it so the hidden
	// front half of the enlarged shell never reaches the fragment shader.
	front_face_cull bool
	// none selects the built-in standard PBR shader.
	shader ?MaterialShader
}

// A material handle. It keeps the caller's description, owns its uniform buffer, descriptor pool and set,
// and holds the usage locks on every texture and material shader it references.
pub struct Material {
pub:
	// Read-only outside the module: changing the maps after creation would invalidate the locks.
	desc MaterialDesc
mut:
	uniform_buffer      Buffer
	descriptor          vulkan.DescriptorSet
	pool                vulkan.DescriptorPool
	resource_id         u64
	resource_generation u64
	destroyed           bool
}

// std140 layout shared by the PBR fragment shader and MaterialUniforms.
struct MaterialUniforms {
mut:
	base_color   [4]f32
	emissive     [4]f32
	factors      [4]f32    // metallic, roughness, normal scale, occlusion strength
	alpha        [4]f32    // cutoff, alpha mode, double-sided, transmission
	uv_transform [5][4]f32 // per map: offset.xy, scale.xy
	uv_rotation  [5][4]f32 // per map: cos, sin, uv set, unused
	// Appended after the original fields so existing custom shaders keep their offsets.
	dielectric             [4]f32    // x = IOR, y..w reserved
	clearcoat              [4]f32    // x = factor, y = roughness, z = normal scale, w reserved
	clearcoat_uv_transform [3][4]f32 // clearcoat, clearcoat roughness, clearcoat normal
	clearcoat_uv_rotation  [3][4]f32
}

// Returns the material's resource token for stale-handle checks.
fn (m &Material) token() ResourceToken {
	return ResourceToken{
		id:         m.resource_id
		generation: m.resource_generation
	}
}

// Lists the optional texture handles the material references. Creation uses it to lock textures;
// destruction uses it to release them.
fn (m &Material) texture_handles() []TextureHandle {
	mut handles := []TextureHandle{}
	for optional in [m.desc.base_color_map, m.desc.metal_rough_map, m.desc.normal_map,
		m.desc.occlusion_map, m.desc.emissive_map, m.desc.clearcoat_map,
		m.desc.clearcoat_roughness_map, m.desc.clearcoat_normal_map] {
		if handle := optional {
			handles << handle
		}
	}
	return handles
}

// MaterialCache is a caller-owned cache of materials shared by repeated OBJ parts. Keys should
// include the material name, source file and texture set. Do not call destroy_material on a cached
// copy; destroy the cache with MaterialCache.destroy before its textures and shaders.
pub struct MaterialCache {
pub mut:
	materials map[string]Material
}

// Returns the cached material for a key, creating and storing it on first use. Use it to share one
// material across repeated OBJ parts.
pub fn (mut cache MaterialCache) get_or_create(mut r Renderer, key string, desc MaterialDesc) !Material {
	if existing := cache.materials[key] {
		return existing
	}
	material := r.create_material(desc)!
	cache.materials[key] = material
	return material
}

// Destroys every material in the cache and clears the map. Call it before the textures and shaders
// those materials borrow.
pub fn (mut cache MaterialCache) destroy(mut r Renderer) ! {
	for key in cache.materials.keys() {
		mut material := cache.materials[key] or { continue }
		r.destroy_material(mut material)!
	}
	cache.materials.clear()
}

// MaterialShaderOptions configures a custom fragment material shader. entry_point names the
// fragment entry point to run.
pub struct MaterialShaderOptions {
pub mut:
	entry_point string = 'main'
}

// A fragment-only material shader. v1 uses the standard PBR vertex shader; replacing vertex
// deformation stays on the CustomPipeline path. The module is owned here and reused by every
// pipeline/material that references this shader.
pub struct MaterialShader {
pub:
	entry_point string
mut:
	module              vulkan.ShaderModule
	resource_id         u64
	resource_generation u64
	destroyed           bool
}

// Returns the shader's resource token for stale-handle and use-count checks.
fn (s &MaterialShader) token() ResourceToken {
	return ResourceToken{
		id:         s.resource_id
		generation: s.resource_generation
	}
}

// Creates a material and locks every texture and shader it references. Validation is atomic: a stale
// handle fails the call before any use count changes. Destroy it outside a frame and before the
// textures and shaders it borrows.
// material_map_bits packs which optional maps a material binds. The mobile shader uses the bits to
// skip texture fetches for factors-only materials; the fallback textures stay bound for desktop.
fn material_map_bits(desc MaterialDesc) int {
	mut bits := 0
	if desc.base_color_map != none {
		bits |= 1
	}
	if desc.metal_rough_map != none {
		bits |= 2
	}
	if desc.emissive_map != none {
		bits |= 4
	}
	return bits
}

pub fn (mut r Renderer) create_material(desc MaterialDesc) !Material {
	r.check_owner_thread()
	if r.lost {
		return error('create_material called after device loss')
	}
	if r.destroyed {
		return error('create_material called after destroy')
	}
	r.check_not_recording('create_material')!
	slots := [desc.base_color_map, desc.metal_rough_map, desc.normal_map, desc.occlusion_map,
		desc.emissive_map, desc.clearcoat_map, desc.clearcoat_roughness_map, desc.clearcoat_normal_map]
	transforms := [desc.base_color_transform, desc.metal_rough_transform, desc.normal_transform,
		desc.occlusion_transform, desc.emissive_transform, desc.clearcoat_transform,
		desc.clearcoat_roughness_transform, desc.clearcoat_normal_transform]
	for i, transform in transforms {
		if transform.uv_set > 1 {
			return error('create_material: map ${i} uses unsupported UV set ${transform.uv_set}')
		}
	}
	if desc.transmission < 0 || desc.transmission > 1 {
		return error('create_material: transmission must be between 0 and 1')
	}
	// KHR_materials_ior allows 0 (the special infinite-IOR/Fresnel-1 case) or values >= 1.
	if !math.is_finite(f64(desc.ior)) || (desc.ior != 0 && desc.ior < 1) {
		return error('create_material: IOR must be finite and 0 or at least 1')
	}
	if desc.emissive_strength < 0 {
		return error('create_material: emissive strength must be non-negative')
	}
	if desc.clearcoat < 0 || desc.clearcoat > 1 {
		return error('create_material: clearcoat must be between 0 and 1')
	}
	if desc.clearcoat_roughness < 0 || desc.clearcoat_roughness > 1 {
		return error('create_material: clearcoat roughness must be between 0 and 1')
	}
	mut handles := []TextureHandle{cap: slots.len}
	for optional in slots {
		if handle := optional {
			if !r.resources.valid(handle.token(), .texture) {
				return error('create_material: texture handle is stale')
			}
			handles << handle
		}
	}
	mut shader_token := ResourceToken{}
	mut has_shader := false
	if shader := desc.shader {
		if !r.resources.valid(shader.token(), .material_shader) {
			return error('create_material: material shader is stale')
		}
		shader_token = shader.token()
		has_shader = true
	}
	for handle in handles {
		r.retain_texture_handle(handle)
	}
	if has_shader {
		r.shader_uses[shader_token.id] = (r.shader_uses[shader_token.id] or { 0 }) + 1
	}
	token := r.resources.register(.material)
	mut material := Material{
		desc:                desc
		resource_id:         token.id
		resource_generation: token.generation
	}
	mut ok := false
	defer {
		if !ok {
			if material.uniform_buffer.handle != vulkan.Buffer(0) {
				material.uniform_buffer.destroy(r.device)
			}
			if material.pool != vulkan.DescriptorPool(0) {
				vulkan.destroy_descriptor_pool(r.device.handle, material.pool, unsafe { nil })
			}
			r.release_material_locks(material)
			r.resources.release(material.token(), .material)
		}
	}
	mut uv_transform := [5][4]f32{}
	mut uv_rotation := [5][4]f32{}
	mut cc_uv_transform := [3][4]f32{}
	mut cc_uv_rotation := [3][4]f32{}
	for i, transform in transforms {
		packed_transform := [transform.offset[0], transform.offset[1], transform.scale[0],
			transform.scale[1]]!
		packed_rotation := [f32(math.cos(transform.rotation)), f32(math.sin(transform.rotation)),
			f32(transform.uv_set), 0.0]!
		if i < 5 {
			uv_transform[i] = packed_transform
			uv_rotation[i] = packed_rotation
		} else {
			cc_uv_transform[i - 5] = packed_transform
			cc_uv_rotation[i - 5] = packed_rotation
		}
	}
	uniforms := MaterialUniforms{
		base_color:             desc.base_color
		emissive:               [desc.emissive[0], desc.emissive[1], desc.emissive[2],
			desc.emissive_strength]!
		factors:                [desc.metallic, desc.roughness, desc.normal_scale,
			desc.occlusion_strength]!
		alpha:                  [desc.alpha_cutoff, f32(int(desc.alpha_mode)),
			if desc.double_sided { f32(1) } else { f32(0) }, desc.transmission]!
		uv_transform:           uv_transform
		uv_rotation:            uv_rotation
		// dielectric.y carries map-presence bits for the mobile shader: bit 0 base colour, bit 1
		// metal/roughness, bit 2 emissive. The desktop shader still reads only x (IOR).
		dielectric:             [desc.ior, f32(material_map_bits(desc)), 0, 0]!
		clearcoat:              [desc.clearcoat, desc.clearcoat_roughness, desc.clearcoat_normal_scale,
			0]!
		clearcoat_uv_transform: cc_uv_transform
		clearcoat_uv_rotation:  cc_uv_rotation
	}
	material.uniform_buffer = r.device.create_host_buffer_with_allocator(r.allocator,
		u64(sizeof(MaterialUniforms)), vulkan.buffer_usage_uniform_buffer_bit)!
	unsafe {
		vmemcpy(material.uniform_buffer.mapped, &uniforms, int(sizeof(MaterialUniforms)))
	}
	fallbacks := [r.white, r.pbr_neutral_orm, r.pbr_flat_normal, r.white, r.pbr_black, r.white,
		r.white, r.pbr_flat_normal]
	mut views := []vulkan.ImageView{cap: 8}
	mut samplers := []vulkan.Sampler{cap: 8}
	for i, slot in slots {
		if handle := slot {
			views << handle.view
			samplers << handle.sampler
		} else {
			views << fallbacks[i].view
			samplers << fallbacks[i].sampler
		}
	}
	descriptor := create_pbr_material_descriptor(r.device, r.pbr_material_layout,
		material.uniform_buffer.handle, views, samplers)!
	material.pool = descriptor.pool
	material.descriptor = descriptor.set
	r.material_count++
	ok = true
	return material
}

// Waits for the GPU, frees the material's descriptor and uniform buffer, releases its texture and
// shader locks, and marks the handle destroyed.
pub fn (mut r Renderer) destroy_material(mut material Material) ! {
	if r.destroyed || material.destroyed {
		return
	}
	r.check_not_recording('destroy_material')!
	if !r.resources.valid(material.token(), .material) {
		return error('destroy_material: material handle is stale')
	}
	r.device.wait_idle()!
	if material.pool != vulkan.DescriptorPool(0) {
		vulkan.destroy_descriptor_pool(r.device.handle, material.pool, unsafe { nil })
		material.pool = vulkan.DescriptorPool(0)
	}
	material.descriptor = vulkan.DescriptorSet(0)
	material.uniform_buffer.destroy(r.device)
	r.release_material_locks(material)
	r.resources.release(material.token(), .material)
	r.material_count--
	material.destroyed = true
}

// Releases the texture and shader usage locks a material holds. Creation failure and normal
// destruction both call it.
fn (mut r Renderer) release_material_locks(material &Material) {
	for handle in material.texture_handles() {
		r.release_texture_handle(handle)
	}
	if shader := material.desc.shader {
		r.release_material_shader(shader)
	}
}

// Registers a fragment shader for material use. The SPIR-V becomes a Vulkan shader module that is
// reused by every material referencing this shader; destruction is rejected while any material still
// holds it.
pub fn (mut r Renderer) create_material_shader(fragment_words []u32,
	options MaterialShaderOptions) !MaterialShader {
	r.check_owner_thread()
	if r.lost {
		return error('create_material_shader called after device loss')
	}
	if r.destroyed {
		return error('create_material_shader called after destroy')
	}
	r.check_not_recording('create_material_shader')!
	if fragment_words.len == 0 {
		return error('create_material_shader: fragment SPIR-V is empty')
	}
	if fragment_words[0] != 0x07230203 {
		return error('create_material_shader: fragment SPIR-V magic is invalid')
	}
	if options.entry_point == '' {
		return error('create_material_shader: entry point must not be empty')
	}
	module := r.device.create_shader_module(fragment_words)!
	token := r.resources.register(.material_shader)
	r.material_shader_modules[token.id] = module
	return MaterialShader{
		entry_point:         options.entry_point
		module:              module
		resource_id:         token.id
		resource_generation: token.generation
	}
}

// Destroys a material shader after checking that no material still uses it. It removes cached
// pipelines and the shader module.
pub fn (mut r Renderer) destroy_material_shader(mut shader MaterialShader) ! {
	if r.destroyed || shader.destroyed {
		return
	}
	r.check_not_recording('destroy_material_shader')!
	if !r.resources.valid(shader.token(), .material_shader) {
		return error('destroy_material_shader: material shader handle is stale')
	}
	if uses := r.shader_uses[shader.resource_id] {
		if uses > 0 {
			return error('destroy_material_shader: shader is still referenced by ${uses} material(s)')
		}
	}
	r.device.wait_idle()!
	r.destroy_pbr_shader_pipelines(shader)
	if shader.module != vulkan.ShaderModule(0) {
		vulkan.destroy_shader_module(r.device.handle, shader.module, unsafe { nil })
	}
	r.material_shader_modules.delete(shader.token().id)
	r.resources.release(shader.token(), .material_shader)
	shader.destroyed = true
}

// Decrements a shader's use count and removes the entry when it reaches zero.
fn (mut r Renderer) release_material_shader(shader MaterialShader) {
	count := r.shader_uses[shader.resource_id] or { 0 }
	if count <= 1 {
		r.shader_uses.delete(shader.resource_id)
	} else {
		r.shader_uses[shader.resource_id] = count - 1
	}
}
