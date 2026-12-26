vulkan — complete Vulkan bindings for V
=======================================

This module is bundled inside Neomys at neomys/vulkan. Its files declare `module vulkan`, and
Neomys imports them as `import neomys.vulkan` and nothing else. No separate install or link is
needed.

Generated from the Khronos registry, not hand-written. vk.v is machine output: edit gen/gen.py and
regenerate, never patch vk.v.

    python3 gen/gen.py          # reads vk.xml, writes vk.v
    python3 gen/coverage.py     # parity report, exit 1 on any gap
    ../scripts/test.sh          # build + run every test (lavapipe, no GPU needed)
    ../scripts/test.sh --gpu    # same matrix on the real driver and display, plus a live resize

Coverage (registry 1.4.363, checked by coverage.py):
    869 commands
    1503 structs, 16 unions, 1,549 structure types
    171 enum blocks + 365 registry type aliases
    4,774 enum and flag members, 3,103 of them contributed by extension blocks
    768 numeric API/extension constants
    7,655 struct/union fields and 2,566 command parameters
    60 handles, 238 bitmask types + 186 flag groups, 11 callbacks

coverage.py walks the registry and checks the generated text: every command and its parameters,
every struct/union field in order, every enum/flag member and every numeric constant, including its
value. A missing name, dropped field, reordered parameter or wrong number fails the gate. Enum
members pass by name or by value (V rejects repeated enum values, so an alias may keep only the core
spelling); flag bits must keep their own constant name and value.

Why it looks the way it does
----------------------------
- No C headers. V declares its own structs and `fn C.vkX(...)` needs no prototype, so nothing depends
  on vulkan/vulkan.h being installed. Struct layout is the generator's job, verified by the tests.
- No loader table, no globals. Commands are `fn C.vkX(...)` externs behind snake_case wrappers,
  linked with `#flag -lvulkan`. Vulkan's own ABI is the abstraction; a second indirection buys nothing.
  Trade-off: a machine without libvulkan fails at load time instead of with a friendly message.
  If that ever matters, the same generated signatures work through dlopen-ed pointers, with no change
  to call sites.
- V naming, not C naming. VkFooBar -> FooBar, vkCmdDrawIndexed -> cmd_draw_indexed, sType -> s_type,
  VK_STRUCTURE_TYPE_APPLICATION_INFO -> StructureType.application_info. Enum members drop the type
  prefix and their vendor tag when the registry puts it in the type name: VkPresentModeKHR members
  become immediate_khr, mailbox_khr, fifo_khr.
- Bit flags are u32/u64 constants, not enums: V has no 64-bit flag enum and PipelineStageFlags2
  needs one. Width comes from the registry, or from the member values for extension-only 64-bit
  groups. Use `vulkan.queue_graphics_bit | vulkan.queue_compute_bit`.
- Aliased registry types become V type aliases (`pub type AccelerationStructureInstanceNV = ...`),
  so extension spellings work without generating duplicate layouts.
- Pointer fields default to `unsafe { nil }`: V requires reference fields to be initialized, and every
  Vulkan pointer is optional except the ones the spec says are not.
- Bitfield structs (the ray-tracing instance types) keep their exact layout as opaque u32 words.
  C bitfield ordering is implementation-defined; the spec defines the layout, so we preserve bytes and
  document the missing names rather than pretend V can express them.
- Platform types we never dereference (Display, HWND, ANativeWindow, CAMetalLayer, …) degrade to voidptr;
  the Xlib scalars VisualID and RROutput stay u64.
- Vulkan Video's codec structures (StdVideoH264*, StdVideoH265*, …) come from the external vk_video
  headers, not vk.xml. Their fields stay opaque `voidptr`, so callers must declare those codec structs
  themselves; every Vulkan-defined VkVideo* type, struct and command is generated normally.
- Windows 32-bit (stdcall) is untested. Everything else uses the default C convention.

What is hand-written here
-------------------------
helpers.v — version encoding, null handles, cstr helpers, pNext casts, extension/layer enumeration.
Everything else in this folder is either generated (vk.v) or the generator itself (gen/).

Testing
-------
Tests live in ../tests, grouped by system (core/, content/, draw/, lighting/, shadows/,
pbr/, graph/, window/, capture/, metrics/). They run against lavapipe (`pacman -S vulkan-swrast`) with
VK_LAYER_KHRONOS_validation enabled. Headless tests run once without DISPLAY; window/Xlib tests run on
one shared Xvfb server, so the same code path a real X11 window will use is exercised by the harness
without paying a server startup per test. Pass/fail is by assertions, stderr must stay empty (any
validation or loader message fails the run), and the parity report gates every command, type, field, parameter, member and numeric value.

    smoke.v          loader, extensions, layers, instance, physical device, queue family, logical device
    device_memory.v  buffer, memory requirements, host-visible heap, bind, map, write, unmap, teardown
    surface_swapchain.v  X11 window, VkSurfaceKHR, capabilities/formats/present modes, swapchain + images
    present_clear.v      neomys.Renderer clear/present, resize, acquire- and present-side recovery
    batch_quads.v        neomys.Renderer batching: quad grid, 16384-quad limit, per-frame reset
    pixels.v             offscreen target pixel test: texture texels, depth, culling, 2D-over-3D order
    capture.v            swapchain capture: render one frame, copy it back, check a known pixel
    golden.v             offscreen golden image compared with tests/golden/frame.ppm
