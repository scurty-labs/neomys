module neomys

// Test support for the out-of-date recovery paths.
//
// These have to be public - tests live in `module main`, and V cannot compile a declaration for tests
// only - so they live here instead of in renderer.v's API.
//
// Why they exist: drivers disagree about where a stale swapchain is reported. NVIDIA keeps handing out
// images from the old swapchain and fails in vkQueuePresentKHR; lavapipe fails in
// vkAcquireNextImageKHR. No window event reaches the acquire path on NVIDIA, so covering both recovery
// paths on both drivers cannot be done with real window changes alone.

// How many out-of-date recoveries have happened, split by the call that reported the condition.
pub fn (r &Renderer) recoveries() (int, int) {
	return r.acquire_recoveries, r.present_recoveries
}

// simulate_acquire_out_of_date makes the next begin_view take the path of a driver that returned
// VK_ERROR_OUT_OF_DATE_KHR from vkAcquireNextImageKHR: recreate the swapchain and report no frame.
pub fn (mut r Renderer) simulate_acquire_out_of_date() {
	r.fake_acquire_out_of_date = true
}

// simulate_present_out_of_date makes the next end_view take the path of vkQueuePresentKHR returning
// out-of-date or suboptimal: present, then recreate the swapchain.
pub fn (mut r Renderer) simulate_present_out_of_date() {
	r.fake_present_out_of_date = true
}

// simulate_device_lost marks the renderer as if the driver had returned VK_ERROR_DEVICE_LOST. It is a
// testing seam for the sticky-loss contract: frame and resource calls must reject, destroy must still
// release what the renderer owns. It does not pretend the Vulkan device is usable afterwards.
pub fn (mut r Renderer) simulate_device_lost() {
	r.lost = true
}
