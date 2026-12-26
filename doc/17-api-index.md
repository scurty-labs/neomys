# Neomys API index: find the call

The module is one flat namespace with nearly 400 public functions, so the generated
[API reference](15-api-reference.md) is organised by source file, which is the wrong shape when you
know the task but not the name. This page is the other direction: a task index into the same API.
Signatures, defaults and public fields stay in chapter 15. That reference leaves out private fields
and the test-only hooks in `testing.v`.

`Renderer` methods are shown without the receiver. Methods on other types include the type name.
Module-level functions have no prefix.

X11 is opt-in at compile time. Compile with `-d x11` to include X11 headers and `-lX11`. The
default build has no X11; `create_window` returns an error. Use `create_sdl_window` or a headless
renderer in the default build.

## Lifecycle and the frame

| I want to… | Call |
| --- | --- |
| open an X11 window and renderer | `create_window`, `create_renderer`, `create_renderer_with_options` |
| use SDL3 for the window | `create_sdl_window`, `create_renderer_from_provider` |
| use a custom window backend | `SurfaceProvider`, `create_renderer_from_provider_with_options` |
| render with no window | `create_headless_renderer`, `create_headless_renderer_with_options`, `create_render_target` |
| run one frame | `create_window_view`, `begin_view`, `end_view` |
| render into a target | `create_target_view`, `create_target_post_view`, `View.pixels`, `tonemap_pixels` |
| resize | `Window.resize` / `take_resize`, `Renderer.resize` |
| control pacing or vsync | `target_fps`, `set_target_fps`, `present_mode`, `set_present_mode` |
| read pixels back | `request_capture`, `capture`, `View.pixels`, `tonemap_pixels` |
| query limits | `caps`, `limits` |
| stop cleanly | `wait_idle`, `destroy` |

## Devices, surfaces and shared textures

| I want to… | Call |
| --- | --- |
| create a Vulkan or null device | `create_device`, `create_headless_device`, `create_null_device`, `DeviceOptions`, `DeviceBackend` |
| inspect a device | `Device.backend`, `Device.is_headless`, `Device.presented`, `Device.primary_surface` |
| add a window surface | `Device.create_surface`, `SurfaceProvider`, `Surface.backend` |
| add a null surface | `Device.create_null_surface` |
| create a renderer on an existing device | `create_renderer_on_device`, `create_headless_renderer_on_device` |
| share one texture across renderers | `Device.create_shared_texture`, `Renderer.draw_shared_texture`, `SharedTexture`, `SharedTexture.owner_device`, `SharedTexture.backend` |
| record a low-level frame | `Device.begin_frame`, `Renderer.create_frame`, `Frame.begin`, `Frame.end`, `Frame.draw_texture`, `Frame.pixels`, `Frame.size`, `Frame.commands`, `Frame.clear_color`, `Frame.is_submitted`, `Frame.backend` |
| destroy a device | `Device.destroy` |

## Geometry and instancing

| I want to… | Call |
| --- | --- |
| upload a mesh once | `upload_mesh`, `upload_meshes`, `destroy_mesh` |
| draw an uploaded mesh | `draw_mesh_handle`, `draw_mesh_handle_textured` |
| draw immediate geometry | `draw_mesh`, `draw_mesh_textured` |
| draw many copies | `draw_mesh_instanced`, `draw_mesh_instanced_handle`, `draw_mesh_instanced_indirect`, `draw_mesh_instanced_gpu` |
| draw transparent geometry | `draw_mesh_transparent`, `draw_mesh_transparent_textured` |
| draw lit geometry | `upload_lit_mesh`, `draw_lit_handle`, `draw_lit_handle_textured`, `draw_lit_handle_textured_masked`, `draw_lit_instanced_handle`, `draw_lit_instanced_handle_textured` |
| draw PBR geometry | `upload_pbr_mesh`, `draw_pbr_handle`, `draw_pbr_instanced_handle`, `pbr_mesh_from_lit`, `generate_tangents` |
| cut geometry apart | `fracture_mesh`, `slice_mesh`, `slice_piece`, `mesh_volume` |
| load OBJ or glTF | `load_obj`, `load_obj_model`, `load_gltf`, `parse_gltf`, `parse_glb` |

## 2D, sprites and text

| I want to… | Call |
| --- | --- |
| draw a rectangle or triangle | `draw_rect`, `draw_triangle` |
| draw a textured, rotated quad with a blend mode | `draw_textured_quad`, `BlendMode` |
| draw sprites | `draw_sprites` (overlay), `draw_sprites_scene` (HDR scene) |
| draw sprites with a blend mode | `draw_sprites_blend`, `draw_sprites_scene_blend` |
| draw sprites with a custom fragment shader | `create_sprite_material`, `draw_sprites_material`, `draw_sprites_scene_material` |
| change custom sprite effect params | `create_sprite_material_with_params`, `set_sprite_material_params`, `SpriteMaterialParams` |
| draw transparent 3D with a blend mode | `draw_mesh_transparent_blend`, `draw_mesh_transparent_textured_blend` |
| draw bitmap text | `neomys.font.create_bitmap_font`, `draw_text`, `text_width` |
| draw runtime TrueType text | `neomys.font.core.load`, `neomys.font.load`, `Settings.mode = .dynamic` or `neomys.font.load_default_text_font_dynamic`, `draw_text`, `wrap_text`, `draw_text_wrapped_aligned`, `metrics` |
| load a BMFont atlas | `neomys.font.load_font_atlas`, `load_font_atlas_memory`, `parse_font_atlas`, `neomys.font.FontAtlas.draw_text` |

## Textures, images and environments

| I want to… | Call |
| --- | --- |
| create or update a texture | `create_texture`, `create_texture_with_options`, `update_texture`, `set_texture`, `destroy_texture` |
| load an image file or bytes | `load_texture_file`, `load_texture_memory`, `decode_image_rgba` |
| load a KTX2 texture | `parse_ktx2`, `load_texture_ktx2` |
| light a PBR scene from an HDR | `load_environment_hdr`, `create_environment_from_sky`, `set_environment`, `clear_environment` (all but `load_environment_hdr` take the view) |

## Render targets, post passes and SSAO

| I want to… | Call |
| --- | --- |
| render offscreen | `create_render_target`, `create_render_target_samples`, `create_render_target_with_options` |
| record a target frame | `create_target_view`, `begin_view`, `end_view`, `View.pixels` |
| own the frame's target and pass scope | `create_window_view`, `create_target_view`, `View.pass_names` |
| run a post pass | `create_target_post_view`, `begin_view`, `end_view`, `set_postfx` |
| draw a custom pipeline into a target | `create_custom_pipeline_for_target`, `create_custom_pipeline_for_target_post`, `draw_custom_handle` |
| toggle window SSAO | `set_window_ssao`, `set_window_ssao_camera`, `window_ssao_active` |
| add SSAO to an offscreen target | `apply_ssao` (returns pixels), `record_ssao` (leaves the result in the target) |
| skip the CPU readback of a target view | `ViewDesc.readback: false`, `View.set_readback` |
| submit a sampled target without blocking on it | `ViewDesc.defer_wait: true`, `View.set_defer_wait` |
| record a frame's target and window passes in one command buffer, one submit | `Renderer.begin_frame`, `Renderer.end_frame` |
| set the alpha cutoff | `View.set_alpha_cutoff` |

## Lights, shadows and sky

| I want to… | Call |
| --- | --- |
| set lights | `View.set_light`, `View.set_lights`, `View.add_light`, `View.clear_lights`, `directional_light`, `point_light`, `spot_light` |
| set ambient, fog or exposure | `View.set_ambient`, `View.set_fog`, `set_exposure` |
| render a shadow map | `create_shadow_map`, `render_shadow_map`, `render_shadow_map_batch`, `use_shadow_map` (take the view) |
| render cascades and spots | `create_shadow_atlas`, `render_shadow_atlas`, `View.set_shadow_options` |
| draw the sky | `draw_sky`, `View.set_sky_camera`, `View.set_sky_colors`, `View.set_sky_params` |
| place a camera | `Camera.view`, `Camera.projection`, `CameraController.update`, `CameraController.update_sdl`, `CameraController.camera` |

## Custom pipelines and reflection

| I want to… | Call |
| --- | --- |
| build a pipeline from SPIR-V | `create_custom_pipeline` |
| draw with it | `draw_custom_handle`, `draw_custom_textured_handle`, `draw_custom_instanced_handle`, `draw_custom_instanced_textured_handle` |
| inspect a binding contract | `CustomPipeline.reflection`, `Renderer.pipeline_reflection` |

## Compute, culling and the render graph

| I want to… | Call |
| --- | --- |
| run a compute pipeline | `create_compute_pipeline`, `create_compute_pipeline_from_spv`, `create_compute_job`, `dispatch_compute` |
| manage storage and uniform buffers | `create_compute_buffer`, `create_storage_buffer`, `create_uniform_buffer`, `update_storage_buffer`, `clear_buffer`, `destroy_buffer` |
| run GPU particles | `create_particles_update_pipeline`, `dispatch_particles` |
| cull on the GPU | `create_cull_system`, `dispatch_cull`, `dispatch_cull_async`, `read_cull_visible`, `draw_culled` |
| declare a graph | `add_resource!`, `add_image`, `add_pass`, `mark_usage`, `mark_image_usage`, `transition_image`, `set_image_layout`, `compile`, `allocate_transients`, `begin_recording`, `execute`, `read_buffer` |
| choose an image layout | `GraphImageLayout`, `GraphUsage` |

## Streaming and async upload

| I want to… | Call |
| --- | --- |
| stream an asset with a budget | `stream_mesh`, `stream_texture`, `stream_buffer`, `stream_tick`, `set_stream_budget`, `stream_stats` |
| prioritise or cancel a stream | `stream_mesh_with_priority`, `stream_texture_options`, `stream_buffer_with_priority`, `cancel_stream` |
| collect a streamed asset | `pop_streamed_mesh`, `pop_streamed_texture`, `pop_streamed_buffer` |
| upload a mesh asynchronously | `begin_async_mesh_upload`, `finish_async_mesh_upload`, `pending`, `completed_handle`, `cancel_async_mesh_upload` |

## Windows and input

| I want to… | Call |
| --- | --- |
| X11 window events | `Window.poll`, `key_down`, `key_pressed`, `take_click`, `take_resize` |
| SDL3 window events | `SdlWindow.poll`, `key_pressed`, `mouse_position`, `take_click`, `take_resize` |

## Metrics and diagnostics

| I want to… | Call |
| --- | --- |
| frame statistics | `stats`, `frame_timing`, `gpu_time_ms` |
| memory and staging statistics | `memory_stats`, `buffer_allocator_stats`, `staging_stats`, `stream_stats` |
| memory ceilings and reclamation | `set_memory_policy`, `memory_policy`, `trim_memory`, `live_buffer_allocations` |
| custom metrics | `set_metric`, `add_metric`, `metric`, `metrics` |
| timers and debug labels | `begin_timer`, `end_timer`, `timer_ms`, `begin_debug_label`, `end_debug_label` |
| validation output | `validation_messages` |
