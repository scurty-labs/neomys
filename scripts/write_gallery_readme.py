#!/usr/bin/env python3
"""Write the polished screenshot gallery README from the captured images."""

from __future__ import annotations

import sys
from pathlib import Path

GROUPS: list[tuple[str, str, list[str]]] = [
    (
        "Basics",
        "Minimal starting points: clear, SDL3, 2D shapes, a batching grid, 3D cubes, text, font quality and device listing.",
        ["clear", "sdl_clear", "triangle", "quad_batch", "rotating_cubes", "text", "font_quality", "enumerate"],
    ),
    (
        "Rendering",
        "Meshes, instancing, transparency, textures, render targets, split views, picking, MSAA, diagnostics and screenshots.",
        [
            "render_to_texture",
            "split_view",
            "picking",
            "textured_cubes",
            "instanced_cubes",
            "lit_cubes",
            "transparent_cubes",
            "indirect_cubes",
            "sprite_instances",
            "msaa_scene",
            "diagnostics_hud",
            "screenshot",
        ],
    ),
    (
        "Lighting",
        "PBR lighting, coloured spot lights with SDF glows, global illumination and depth SSAO.",
        ["lighting", "colored_lights", "gi_room", "ssao"],
    ),
    (
        "Shadows",
        "Shadow maps, a moving spot shadow atlas and alpha-tested foliage shadows.",
        ["shadow_cubes", "dynamic_shadows", "tree_shadows"],
    ),
    (
        "Compute",
        "GPU-driven transforms, render graph particles, culling and indirect draws.",
        ["compute_particles", "graph_particles", "gpu_culled_cubes"],
    ),
    (
        "Shaders",
        "Custom SPIR-V pipelines: plasma, Mandelbrot and a ray-marched black hole.",
        ["custom_shader", "mandelbrot", "blackhole"],
    ),
    (
        "PBR and showcase",
        "Materials, streaming textures, the glTF ship viewer and the full stylized nature scene.",
        ["model_viewer", "streaming_assets", "ship", "nature-scene"],
    ),
    (
        "Benchmarks",
        "Measurement programs for instancing, scene workload and headless readback.",
        ["instancing_bench", "perf_audit", "offscreen_bench"],
    ),
]

# slug -> (title, description, command)
EXAMPLES: dict[str, tuple[str, str, str]] = {
    "clear": (
        "Clear",
        "The smallest windowed program: create an SDL3 window and renderer, clear the view to a deep indigo color and present one frame at a time. No draws, no HUD, no extra state.",
        "./scripts/run_example.sh clear",
    ),
    "sdl_clear": (
        "SDL3 clear",
        "A clear-only frame that creates its SDL3 window directly with explicit resizable and high-pixel-density flags, then renders through the SurfaceProvider interface.",
        "./scripts/run_example.sh sdl_clear",
    ),
    "triangle": (
        "Triangle",
        "A translucent 2D rectangle and a layered warm triangle sharing one 2D batch, with a glass-style HUD title.",
        "./scripts/run_example.sh triangle",
    ),
    "quad_batch": (
        "Quad batch",
        "Forty-eight by thirty animated tiles in one batch and one indexed draw. A travelling wave moves a teal, violet and coral palette across the grid.",
        "./scripts/run_example.sh quad_batch",
    ),
    "rotating_cubes": (
        "Rotating cubes",
        "Five colored cubes orbit on a ring, each with its own slow spin. The depth buffer resolves occlusion between them.",
        "./scripts/run_example.sh rotating_cubes",
    ),
    "text": (
        "Text specimen",
        "A type and color specimen using the bundled DejaVu Sans face: a pulsing display title, uppercase, lowercase, digits, punctuation and a row of palette swatches.",
        "./scripts/run_example.sh text",
    ),
    "font_quality": (
        "Font quality",
        "An antialiased font quality sheet: dynamic SDF text from small HUD sizes to large display sizes, a live scale swatch, a fixed-bitmap comparison, atlas details and a measured draw-cost comparison against the bitmap path.",
        "./scripts/run_example.sh font_quality",
    ),
    "enumerate": (
        "Enumerate",
        "A headless Vulkan device report using the raw bindings: loader version, instance extensions, physical devices, queue families and memory heaps.",
        "./scripts/run_example.sh enumerate",
    ),
    "render_to_texture": (
        "Render to texture",
        "A 3D scene is rendered into an offscreen target and then sampled as a textured rectangle in the window, with a border and readable HUD.",
        "./scripts/run_example.sh render_to_texture",
    ),
    "split_view": (
        "Split view",
        "One scene rendered into two targets from two cameras and two key lights, warm on the left and cool on the right, then composited side by side.",
        "./scripts/run_example.sh split_view",
    ),
    "picking": (
        "Object-ID picking",
        "Four colored cubes bob and spin. Clicking renders flat object IDs to an offscreen target and reads one pixel to highlight the picked cube.",
        "./scripts/run_example.sh picking",
    ),
    "textured_cubes": (
        "Textured cubes",
        "Three cubes sample a generated 64x64 atlas with rich coral, teal, violet and gold quadrant patterns on every face.",
        "./scripts/run_example.sh textured_cubes",
    ),
    "instanced_cubes": (
        "Instanced cubes",
        "An 8x8x8 grid of 512 pastel cubes drawn with one instanced call; transforms and tints live in the frame instance buffer.",
        "./scripts/run_example.sh instanced_cubes",
    ),
    "lit_cubes": (
        "Lit cubes",
        "The same 512-cube grid with per-face normals and a warm directional light, shaded by the lit pipeline in one instanced draw.",
        "./scripts/run_example.sh lit_cubes",
    ),
    "transparent_cubes": (
        "Transparent cubes",
        "Six faceted glass cubes orbit a warm golden core. The renderer sorts them back to front and blends them over the opaque layer so each layer stays distinct.",
        "./scripts/run_example.sh transparent_cubes",
    ),
    "indirect_cubes": (
        "Indirect cubes",
        "A 512-cube grid split into four Vulkan indirect draw records and issued with one indexed-indirect call.",
        "./scripts/run_example.sh indirect_cubes",
    ),
    "sprite_instances": (
        "Sprite instances",
        "A 16x16 grid of 256 tinted checker sprites drawn with one instanced call, each with its own pixel-space transform and tint.",
        "./scripts/run_example.sh sprite_instances",
    ),
    "msaa_scene": (
        "MSAA comparison",
        "The same spinning cubes rendered into a single-sample target and a 4x MSAA target, shown side by side so the smoother edges are easy to compare.",
        "./scripts/run_example.sh msaa_scene",
    ),
    "diagnostics_hud": (
        "Diagnostics HUD",
        "An animated cube scene with a clean diagnostics overlay: frame timing, CPU scopes, draw statistics, validation messages, memory and budget bars.",
        "./scripts/run_example.sh diagnostics_hud",
    ),
    "screenshot": (
        "Headless screenshot",
        "A windowless renderer draws a small 3D scene and HUD overlay into an offscreen target, reads it back and writes a PPM file.",
        "./scripts/run_example.sh screenshot",
    ),
    "lighting": (
        "Lighting lab",
        "A single tour of the lighting model: shadowed sun, warm and cool point lights, sweeping and rim spots, fog, sky, SSAO and alpha-tested foliage.",
        "./scripts/run_example.sh lighting",
    ),
    "colored_lights": (
        "Colored lights",
        "Red, green and blue spot lights orbit three cubes, each casting its own shadow-atlas tile and drawing a soft SDF glow with its own shape and intensity.",
        "./scripts/run_example.sh colored_lights",
    ),
    "gi_room": (
        "GI room",
        "A classic Cornell-style room with a cube and sphere lit by a warm ceiling lamp. Press G to toggle global illumination and I to inspect indirect light.",
        "./scripts/run_example.sh gi_room",
    ),
    "ssao": (
        "Depth SSAO",
        "A twilight scene with five pastel cubes rendered into an offscreen target, then multiplied by a 24-tap screen-space ambient occlusion pass and composited with a border and HUD.",
        "./scripts/run_example.sh ssao",
    ),
    "shadow_cubes": (
        "Shadow cubes",
        "A 216-cube grid lit by a warm directional sun, rendered into a depth map and shaded with dynamic shadows.",
        "./scripts/run_example.sh shadow_cubes",
    ),
    "dynamic_shadows": (
        "Dynamic spot shadows",
        "A yard of coloured cubes on a floor under a spot light that follows a figure-8 path. Its 1024px shadow tile is rebuilt every frame with a dim cool fill.",
        "./scripts/run_example.sh dynamic_shadows",
    ),
    "tree_shadows": (
        "Tree and bush shadows",
        "Nature-kit tree and flowering bush on a grass floor. Alpha-tested leaf cards cast detailed shadows while an orthographic sun shadow map updates each frame.",
        "./scripts/run_example.sh tree_shadows",
    ),
    "compute_particles": (
        "Compute particles",
        "A compute shader writes 1024 cube transforms into a storage buffer that feeds an instanced draw directly, with no per-frame CPU instance upload.",
        "./scripts/run_example.sh compute_particles",
    ),
    "graph_particles": (
        "Graph particles",
        "A render graph seeds, updates and draws a 1024-particle field. The HUD reports the compiled pass order, transient aliases and recorded barriers.",
        "./scripts/run_example.sh graph_particles",
    ),
    "gpu_culled_cubes": (
        "GPU culling",
        "Eight thousand cubes are frustum-culled by a compute pass that compacts visible instances into indirect draw commands, then drawn with one indirect-count call.",
        "./scripts/run_example.sh gpu_culled_cubes",
    ),
    "custom_shader": (
        "Custom shader",
        "A user-authored vertex and fragment SPIR-V pipeline draws a fullscreen animated plasma; the HUD explains the push-constant inputs.",
        "./scripts/run_example.sh custom_shader",
    ),
    "mandelbrot": (
        "Mandelbrot set",
        "A fragment shader iterates the Mandelbrot set with a smooth palette and automatically dives into a deep valley. Arrow keys zoom and pan, R restarts the tour.",
        "./scripts/run_example.sh mandelbrot",
    ),
    "blackhole": (
        "Black hole",
        "A per-pixel Schwarzschild black hole with gravitational lensing, a photon ring, Doppler-beamed accretion disk and a procedural sky. Left/Right or A/D orbit, Up/Down change inclination, +/- or W/S change distance, Space toggles auto orbit, R resets and H hides the HUD.",
        "./scripts/run_example.sh blackhole",
    ),
    "model_viewer": (
        "Model viewer",
        "Loads the bundled UV sphere OBJ and renders it with a warm pearl PBR material, key and fill lights and a procedural twilight sky. The sphere turns slowly; A/D orbit, W/S change height and +/- zoom.",
        "./scripts/run_example.sh model_viewer",
    ),
    "streaming_assets": (
        "Streaming assets",
        "A 10x6 grid of cubes whose bright ring textures stream in under a fixed per-frame budget. The HUD shows queue depth, transfer slots, progress and completion.",
        "./scripts/run_example.sh streaming_assets",
    ),
    "ship": (
        "Ship viewer",
        "Loads the compressed glTF ship, uploads its embedded textures and PBR materials, and views it with an orbiting camera. A/D orbit, +/- zoom, Space pauses.",
        "./scripts/run_example.sh ship",
    ),
    "nature-scene": (
        "Stylized nature",
        "The full showcase: a stylized forest valley with instanced trees, foliage wind sway and shadows, soft sky, fog, SSAO and an autonomous camera loop.",
        "./scripts/run_example.sh nature-scene",
    ),
    "instancing_bench": (
        "Instancing benchmark",
        "An A/B timing benchmark comparing 512 individual draw calls with one instanced draw over the same cube grid and scene.",
        "./scripts/run_example.sh instancing_bench",
    ),
    "perf_audit": (
        "Performance audit",
        "A multi-scenario benchmark (lit, instanced, shadowed and more) that prints frame timing and GPU cost for each path.",
        "./scripts/run_example.sh perf_audit",
    ),
    "offscreen_bench": (
        "Offscreen benchmark",
        "A headless benchmark that renders rotating cubes and an overlay strip into a 640x360 target with full submit, wait and readback cost each frame.",
        "./scripts/run_example.sh offscreen_bench",
    ),
}


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: write_gallery_readme.py OUT_DIR", file=sys.stderr)
        return 2
    out = Path(sys.argv[1])
    examples_dir = out / "examples"
    tests_dir = out / "tests"

    captured = {slug for slug in EXAMPLES if (examples_dir / f"{slug}.png").exists()}
    lines: list[str] = [
        "# Neomys screenshot gallery",
        "",
        "A visual tour of every Neomys example, captured from the current tree. Windowed examples run on a",
        "private Xvfb display with software Vulkan; the headless examples keep their frame or terminal output.",
        "",
    ]
    if (out / "contact-examples.png").exists():
        lines += [
            "<p align=\"center\"><img src=\"contact-examples.png\" width=\"920\" alt=\"Contact sheet of all Neomys examples\"></p>",
            "",
        ]
    lines += [
        "Run any example from `shrew/neomys/` with `./scripts/run_example.sh NAME`. The `nature-scene` and",
        "`ship` showcase examples also need the sibling `neomys-examples/` assets in the full repository checkout.",
        "Regenerate this folder with `./scripts/capture_gallery.sh` from `shrew/neomys/`.",
        "",
    ]
    if not captured:
        lines += [
            "## Example screenshots",
            "",
            "No example screenshots are present in this folder yet. Run",
            "`shrew/neomys/scripts/capture_gallery.sh OUT examples` to generate them.",
            "",
        ]
    else:
        for group, blurb, slugs in GROUPS:
            present = [slug for slug in slugs if slug in captured]
            if not present:
                continue
            lines += [f"## {group}", "", blurb, ""]
            for slug in present:
                title, description, command = EXAMPLES[slug]
                lines += [
                    f"### {title}",
                    "",
                    f"<a href=\"examples/{slug}.png\"><img src=\"examples/{slug}.png\" width=\"720\" alt=\"{title} screenshot\"></a>",
                    "",
                    description,
                    "",
                    f"**Run:** `{command}`",
                    "",
                ]

    lines += [
        "## Test visuals",
        "",
        "The test suite can also save its visual readbacks. These are diagnostic images from individual",
        "rendering tests, not example screens.",
        "",
    ]
    test_images = sorted(tests_dir.glob("*.png")) if tests_dir.exists() else []
    if test_images:
        lines += ["| Test visual | Screenshot |", "| --- | --- |"]
        for image in test_images:
            name = image.stem
            lines.append(f"| `{name}` | [PNG](tests/{name}.png) |")
        lines += [
            "",
            "Assertion-only tests, clear-only setup frames and tests without a draw have no image here.",
            "Run `shrew/neomys/scripts/test.sh` for their pass/fail result.",
        ]
    else:
        lines += ["No test images are present in this gallery folder."]
    lines.append("")

    out.mkdir(parents=True, exist_ok=True)
    (out / "README.md").write_text("\n".join(lines))
    print(f"wrote {out / 'README.md'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
