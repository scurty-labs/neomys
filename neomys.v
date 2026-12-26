module neomys

// Neomys is Shrew's Vulkan renderer. The public surface is Renderer, the window providers (X11
// Window and SdlWindow, built on the SurfaceProvider interface), View and Frame, and the low-level
// Device/Surface/SharedTexture layer. Renderer provides multiple frames in flight, resize handling,
// a pixel-space 2D batch, depth-tested 3D meshes driven by mathx matrices, lit and PBR paths,
// textures, offscreen RenderTargets with readback (also headless), swapchain capture, async mesh
// uploads, budgeted mesh and texture streaming, shadows, SSAO, sky, glow, post effects, compute,
// culling, pipeline caches with reflection, a render graph, debug labels, timers and diagnostics.
// GpuDevice, swapchain, frame slots and pipeline internals stay private.
