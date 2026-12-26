module vulkan

// Idiomatic helpers over the generated raw bindings.
// Everything here is hand-written; vk.v is generated and must not be edited.

// ---- version encoding (VK_MAKE_VERSION / VK_MAKE_API_VERSION) ----

pub fn make_version(major u32, minor u32, patch u32) u32 {
	return (major << 22) | (minor << 12) | patch
}

pub fn make_api_version(variant u32, major u32, minor u32, patch u32) u32 {
	return (variant << 29) | make_version(major, minor, patch)
}

pub fn version_major(v u32) u32 {
	return v >> 22
}

pub fn version_minor(v u32) u32 {
	return (v >> 12) & 0x3ff
}

pub fn version_patch(v u32) u32 {
	return v & 0xfff
}

pub fn api_version_variant(v u32) u32 {
	return v >> 29
}

pub const api_version_1_0 = u32((1 << 22) | (0 << 12) | 0)
pub const api_version_1_1 = u32((1 << 22) | (1 << 12) | 0)
pub const api_version_1_2 = u32((1 << 22) | (2 << 12) | 0)
pub const api_version_1_3 = u32((1 << 22) | (3 << 12) | 0)
pub const api_version_1_4 = u32((1 << 22) | (4 << 12) | 0)

pub fn version_string(v u32) string {
	return '${version_major(v)}.${version_minor(v)}.${version_patch(v)}'
}

// ---- null handles ----
// V needs an explicit cast to assign nil to a handle alias; keep that noise in one place.

pub fn null_instance() Instance {
	return Instance(unsafe { nil })
}

pub fn is_null_instance(i Instance) bool {
	return voidptr(i) == unsafe { nil }
}

pub fn null_device() Device {
	return Device(unsafe { nil })
}

// ---- small C-interop conveniences ----

// cstr returns a NUL-terminated pointer for the duration of the call.
// V strings are not NUL-terminated in general, so this is the only safe way to hand one to Vulkan.
pub fn cstr(s string) &char {
	return s.str
}

// cstr_array borrows pointers to caller-owned strings; the caller must keep the strings alive.
pub fn cstr_array(strings []string) []&char {
	mut out := []&char{cap: strings.len}
	for s in strings {
		out << s.str
	}
	return out
}

// ---- pNext chain building ----
// Vulkan's pNext chains are untyped in V by design; these helpers make the cast explicit and
// keep the generated structs free of V generics.

pub fn pnext[T](node &T) voidptr {
	return voidptr(node)
}

// next_struct is the inverse: treat a pNext pointer as a concrete struct.
pub fn next_struct[T](p voidptr) &T {
	return &T(p)
}

// ---- feature/extension queries ----

pub fn enumerate_instance_extensions() ![]ExtensionProperties {
	mut count := u32(0)
	if enumerate_instance_extension_properties(unsafe { nil }, &count, unsafe { nil }) != .success {
		return error('vkEnumerateInstanceExtensionProperties failed')
	}
	mut props := []ExtensionProperties{len: int(count)}
	if count > 0 && enumerate_instance_extension_properties(unsafe { nil }, &count, unsafe { &props[0] }) != .success {
		return error('vkEnumerateInstanceExtensionProperties (second call) failed')
	}
	return props
}

pub fn enumerate_instance_layers() ![]LayerProperties {
	mut count := u32(0)
	if enumerate_instance_layer_properties(&count, unsafe { nil }) != .success {
		return error('vkEnumerateInstanceLayerProperties failed')
	}
	mut props := []LayerProperties{len: int(count)}
	if count > 0 && enumerate_instance_layer_properties(&count, unsafe { &props[0] }) != .success {
		return error('vkEnumerateInstanceLayerProperties (second call) failed')
	}
	return props
}
