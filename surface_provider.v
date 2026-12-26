module neomys

import neomys.vulkan

// SurfaceProvider is the window-side contract needed to create a windowed renderer. It deliberately
// contains no input or event methods: rendering only needs a title, a pixel size, the instance
// extensions required by the platform, and a Vulkan surface.
//
// Implementations own their native window and the surface they create. Renderer calls
// destroy_surface before it destroys the Vulkan instance; the implementation must keep the native
// window alive until after that call.
pub interface SurfaceProvider {
	title() string
	size() (u32, u32)
	surface_extensions() []string
	create_surface(instance vulkan.Instance) !vulkan.SurfaceKHR
	destroy_surface(instance vulkan.Instance, surface vulkan.SurfaceKHR)
}
