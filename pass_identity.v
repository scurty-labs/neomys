module neomys

// PassIdentity is a renderer-local token for one dynamic-rendering target/pass generation. It
// replaces the old VkRenderPass handle as a compatibility key: pipelines and custom draws compare
// this token when a target or swapchain is recreated, without creating a render-pass object.
type PassIdentity = u64

// Reports whether the token names a real pass generation. Zero is the invalid or unset token.
fn (p PassIdentity) valid() bool {
	return p != PassIdentity(0)
}

// Mints the next pass token for a new target or swapchain generation. Pipelines use it to reject work
// from an older pass.
fn (mut r Renderer) next_pass_identity() PassIdentity {
	if dev := r.device_ref {
		return dev.next_pass_identity()
	}
	r.pass_counter++
	return PassIdentity(r.pass_counter)
}
