module neomys

// ResourceKind separates handles that share the same generation counter. A handle can only be used
// with the renderer that created it, and only while its recorded generation is still live.
enum ResourceKind {
	mesh
	texture
	lit_mesh
	compute_buffer
	compute_job
	render_target
	shadow_map
	shadow_atlas
	cull_system
	custom_pipeline
	material
	material_shader
	pbr_mesh
}

struct ResourceToken {
	id         u64
	generation u64
}

struct ResourceRecord {
	kind       ResourceKind
	generation u64
}

// ResourceRegistry is deliberately small: it does not own Vulkan objects, it only records which
// public handles are live. Copies of a destroyed handle keep their old token and fail validation.
struct ResourceRegistry {
mut:
	next_id u64
	live    map[u64]ResourceRecord
}

// register issues a fresh token for a public handle. The token lets later calls prove that a copied
// handle still names a live resource of the expected kind.
fn (mut r ResourceRegistry) register(kind ResourceKind) ResourceToken {
	if r.next_id == 0 {
		r.next_id = 1
	}
	id := r.next_id
	r.next_id++
	generation := id
	r.live[id] = ResourceRecord{
		kind:       kind
		generation: generation
	}
	return ResourceToken{
		id:         id
		generation: generation
	}
}

// valid reports whether a token still names a live resource of this kind. Callers use it before
// touching a handle, so stale or cross-kind copies fail cleanly instead of reaching freed GPU objects.
fn (r &ResourceRegistry) valid(token ResourceToken, kind ResourceKind) bool {
	record := r.live[token.id] or { return false }
	return record.kind == kind && record.generation == token.generation
}

// release retires a live token and returns whether it matched. A second release of the same token
// returns false, which keeps double-destroy paths harmless.
fn (mut r ResourceRegistry) release(token ResourceToken, kind ResourceKind) bool {
	if !r.valid(token, kind) {
		return false
	}
	r.live.delete(token.id)
	return true
}

// count returns the number of live registered resources. It is useful for diagnostics and for tests
// that check every handle was released.
fn (r &ResourceRegistry) count() int {
	return r.live.len
}
