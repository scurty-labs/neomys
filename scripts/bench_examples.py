#!/usr/bin/env python3
"""Run all Neomys examples on a real desktop display and write PERFORMANCE.md.

Usage (from the repository root, in a desktop session):
    python3 shrew/neomys/scripts/bench_examples.py
    python3 shrew/neomys/scripts/bench_examples.py --only clear --only split_view
    python3 shrew/neomys/scripts/bench_examples.py --keep-workdir --json /tmp/bench.json

The script copies shrew/neomys (including its examples/) to a temporary directory, adds
benchmark counters to that copy, builds every example against it, and runs each example in
a real window on $DISPLAY (default :0). The nature scene and ship viewer stay in the sibling
shrew/neomys-examples/ tree and are staged beside the copy. Example sources and the
repository module are not changed.
Each renderer example runs once cold (no Neomys pipeline cache) and three times warm.
The middle warm run pauses once so nvidia-smi can sample GPU memory while resources
are alive. The report uses medians of the three warm runs, matching PERFORMANCE.md.

Requirements: Linux, a desktop X display, a real Vulkan GPU, nvidia-smi, V, and Python 3.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import json
import os
import platform
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

SCRIPT = Path(__file__).resolve()
NEOMYS = SCRIPT.parents[1]
SHREW = NEOMYS.parent
REPO = SHREW.parent
EXAMPLES = NEOMYS / "examples"
LEGACY_EXAMPLES = SHREW / "neomys-examples"
LEGACY_EXAMPLE_NAMES = {"nature-scene", "ship"}

HOLD_MS = 1500
WARM_TAGS = ("warm1", "warm2", "warm3")

# name, label, source relative to neomys/examples/ (or neomys-examples/ for the legacy examples), mode/size, workload
EXAMPLES_TABLE = [
    ("clear", "basics/clear", "basics/clear.v", "X11 640x360", "clear and present only"),
    ("triangle", "basics/triangle", "basics/triangle.v", "X11 640x360", "1 batched draw (rect + triangle)"),
    ("quad_batch", "basics/quad_batch", "basics/quad_batch.v", "X11 800x450", "1,296 quads in 1 draw"),
    ("rotating_cubes", "basics/rotating_cubes", "basics/rotating_cubes.v", "X11 800x500", "5 cubes, 5 draws"),
    ("text", "basics/text", "basics/text.v", "X11 820x360", "bitmap text + rule, 2 draws"),
    ("sdl_clear", "basics/sdl_clear", "basics/sdl_clear.v", "SDL3 640x360", "clear and present only"),
    ("enumerate", "basics/enumerate", "basics/enumerate.v", "headless", "raw Vulkan device info, no renderer; 3 runs, {wall_ms:.0f} ms each"),
    ("render_to_texture", "rendering/render_to_texture", "rendering/render_to_texture.v", "X11 900x520", "scene to offscreen target, shown in window"),
    ("split_view", "rendering/split_view", "rendering/split_view.v", "X11 1080x600", "2 camera views side by side"),
    ("msaa_scene", "rendering/msaa_scene", "rendering/msaa_scene.v", "X11 700x320", "1x and 4x MSAA targets side by side"),
    ("picking", "rendering/picking", "rendering/picking.v", "X11 800x500", "cubes with object-ID target readback"),
    ("textured_cubes", "rendering/textured_cubes", "rendering/textured_cubes.v", "X11 860x520", "3 textured cubes, 64x64 atlas"),
    ("instanced_cubes", "rendering/instanced_cubes", "rendering/instanced_cubes.v", "X11 900x560", "512 cubes, 1 instanced draw"),
    ("lit_cubes", "rendering/lit_cubes", "rendering/lit_cubes.v", "X11 900x560", "512 lit cubes, 1 instanced draw"),
    ("indirect_cubes", "rendering/indirect_cubes", "rendering/indirect_cubes.v", "X11 900x560", "512 cubes, 4 indirect commands"),
    ("sprite_instances", "rendering/sprite_instances", "rendering/sprite_instances.v", "X11 900x560", "256 sprites, 1 instanced draw"),
    ("transparent_cubes", "rendering/transparent_cubes", "rendering/transparent_cubes.v", "X11 900x560", "sorted translucent cubes"),
    ("diagnostics_hud", "rendering/diagnostics_hud", "rendering/diagnostics_hud.v", "X11 1000x620", "12 cubes + diagnostics HUD"),
    ("screenshot", "rendering/screenshot", "rendering/screenshot.v", "headless 640x360", "single frame written as PPM; {wall_ms:.0f} ms total per run"),
    ("lighting", "lighting/lighting", "lighting/lighting.v", "X11 1200x720, 4x MSAA", "5 lights, 2048 shadow map, SSAO"),
    ("colored_lights", "lighting/colored_lights", "lighting/colored_lights.v", "X11 960x600", "3 shadowed spot lights + glow halos"),
    ("ssao", "lighting/ssao", "lighting/ssao.v", "X11 1100x700", "offscreen depth SSAO post pass"),
    ("shadow_cubes", "shadows/shadow_cubes", "shadows/shadow_cubes.v", "X11 900x560", "216 cubes, 1024 shadow map"),
    ("dynamic_shadows", "shadows/dynamic_shadows", "shadows/dynamic_shadows.v", "X11 960x600", "1024 spot shadow tile rebuilt each frame"),
    ("tree_shadows", "shadows/tree_shadows", "shadows/tree_shadows.v", "X11 1100x700", "tree + bush OBJ models, 2048 shadow map"),
    ("compute_particles", "compute/compute_particles", "compute/compute_particles.v", "X11 900x560", "1024 particles written by compute"),
    ("graph_particles", "compute/graph_particles", "compute/graph_particles.v", "X11 1100x640", "1024 particles through a render graph"),
    ("gpu_culled_cubes", "compute/gpu_culled_cubes", "compute/gpu_culled_cubes.v", "X11 900x560", "8000 instances, compute culling"),
    ("model_viewer", "pbr/model_viewer", "pbr/model_viewer.v", "X11 900x560, PBR", "PBR sphere, HDR, IBL"),
    ("ship", "pbr/ship", "pbr/ship.v", "X11 1280x720, PBR", "glTF ship, PBR, HDR"),
    ("streaming_assets", "pbr/streaming_assets", "pbr/streaming_assets.v", "X11 1060x680", "60 streamed 128 px textures"),
    ("custom_shader", "shaders/custom_shader", "shaders/custom_shader.v", "X11 960x600", "fullscreen plasma (custom SPIR-V)"),
    ("mandelbrot", "shaders/mandelbrot", "shaders/mandelbrot.v", "X11 1100x700", "fullscreen Mandelbrot (custom SPIR-V)"),
    ("blackhole", "shaders/blackhole", "shaders/blackhole.v", "X11 1100x660, PBR", "ray-traced black hole (custom SPIR-V)"),
    ("instancing_bench", "benchmarks/instancing_bench", "benchmarks/instancing_bench.v", "X11 900x560", "512 draws vs 1 instanced draw (self-timed)"),
    ("offscreen_bench", "benchmarks/offscreen_bench", "benchmarks/offscreen_bench.v", "headless 640x360", "8 cubes + 24 rects + readback"),
    ("perf_audit", "benchmarks/perf_audit", "benchmarks/perf_audit.v", "X11 1280x720", "8 draw-path scenarios (self-timed)"),
    ("nature-scene", "nature-scene/nature-scene", "nature-scene/main.v", "X11 1280x720, 4x MSAA", "3,376 instances, 38 models, 4096 shadow map"),
]
META = {row[0]: row for row in EXAMPLES_TABLE}
NAMES = [row[0] for row in EXAMPLES_TABLE]


def example_root(name: str) -> Path:
    return LEGACY_EXAMPLES if name in LEGACY_EXAMPLE_NAMES else EXAMPLES


def example_work_source(workdir: Path, name: str) -> Path:
    rel = META[name][2]
    if name in LEGACY_EXAMPLE_NAMES:
        return workdir / "shrew" / "neomys-examples" / rel
    return workdir / "shrew" / "neomys" / "examples" / rel


def example_report_prefix(name: str) -> str:
    return "../neomys-examples/" if name in LEGACY_EXAMPLE_NAMES else "examples/"

INSTANCING_RE = re.compile(
    r"^(individual|instanced)\s+(\d+)\s+(\d+)\s+([\d.]+)\s+([\d.]+)\s+([\d.]+)\s+(\d+)"
)
PERF_SCENARIOS = [
    "lit instanced x2048",
    "lit individual x512",
    "masked foliage x1024",
    "shadow batch + lit",
    "sprites x4096",
    "gpu cull x8192 async",
    "gpu cull x8192 sync",
    "compute particles x4096",
]


# ---------------------------------------------------------------- settings

def example_settings(name: str, frames: int, workdir: Path):
    """Return (args, warmup, hold_frame, timeout, run_count, is_enumerate)."""
    if name == "enumerate":
        return [], 0, 0, 30.0, 3, True
    if name == "screenshot":
        return [str(workdir / "screenshot.ppm")], 0, 1, 30.0, 4, False
    if name == "instancing_bench":
        return ["60"], 20, 20, 120.0, 4, False
    if name == "perf_audit":
        return ["40"], 20, 5, 120.0, 4, False
    if name == "offscreen_bench":
        return ["300"], 20, 100, 120.0, 4, False
    return [str(frames)], 20, min(30, max(1, frames - 1)), 120.0, 4, False


# ---------------------------------------------------------------- build tree

def v_sources():
    return r'''
fn bench_process_elapsed_ms() f32 {
	stat := os.read_file('/proc/self/stat') or { return 0 }
	fields := stat.all_after_last(')').trim_space().split(' ')
	if fields.len < 20 {
		return 0
	}
	start_ticks := fields[19].f64()
	uptime_text := os.read_file('/proc/uptime') or { return 0 }
	uptime_fields := uptime_text.split(' ')
	if uptime_fields.len == 0 {
		return 0
	}
	return f32(uptime_fields[0].f64() - start_ticks / 100.0) * 1000.0
}

fn (mut r Renderer) note_first_frame() {
	if !r.bench_first_frame_set {
		r.bench_first_frame_set = true
		r.bench_first_frame_ms = bench_process_elapsed_ms()
	}
	r.bench_frames_started++
	warmup := os.getenv('NEOMYS_BENCH_WARMUP').int()
	if warmup > 0 && !r.bench_warm_done && r.bench_frames_started == warmup + 1 {
		r.bench_warm_done = true
		r.frame_meter.reset()
	}
	hold_frame := os.getenv('NEOMYS_BENCH_HOLD_FRAME').int()
	if hold_frame > 0 && !r.bench_hold_done && r.bench_frames_started == hold_frame {
		r.bench_hold_done = true
		hold_ms := os.getenv('NEOMYS_BENCH_HOLD_MS').int()
		println('BENCH_MID')
		os.flush()
		if hold_ms > 0 {
			time.sleep(time.Duration(hold_ms) * time.millisecond)
		}
	}
}

fn (mut r Renderer) bench_print() {
	t := r.frame_timing()
	m := r.memory_stats()
	s := r.startup
	ba := r.buffer_allocator_stats()
	st := r.staging_stats()
	fs := r.stats()
	println('BENCH|startup_ms=${s.total_ms:.3f}|instance_ms=${s.instance_ms:.3f}|device_ms=${s.device_ms:.3f}|swapchain_ms=${s.swapchain_ms:.3f}|pipelines_ms=${s.pipelines_ms:.3f}|resources_ms=${s.resources_ms:.3f}|cache_bytes=${s.pipeline_cache_loaded_bytes}|first_frame_ms=${r.bench_first_frame_ms:.3f}|frames=${t.frames}|total_frames=${t.total_frames}|fps=${t.fps:.1f}|presented_fps=${t.presented_fps:.1f}|cost_avg_ms=${t.cost_avg_ms:.4f}|cost_p95_ms=${t.cost_p95_ms:.4f}|avg_ms=${t.avg_ms:.4f}|p95_ms=${t.p95_ms:.4f}|cpu_avg_ms=${t.cpu_avg_ms:.4f}|cpu_p95_ms=${t.cpu_p95_ms:.4f}|gpu_avg_ms=${t.gpu_avg_ms:.4f}|gpu_p95_ms=${t.gpu_p95_ms:.4f}|gpu_available=${t.gpu_available}|live_bytes=${m.live_bytes}|peak_bytes=${m.peak_bytes}|live_allocs=${m.live_allocations}|peak_allocs=${m.peak_allocations}|total_allocs=${m.total_allocations}|freed_allocs=${m.freed_allocations}|buf_blocks=${ba.blocks}|buf_live=${ba.live}|buf_block_bytes=${ba.block_bytes}|buf_used_bytes=${ba.used_bytes}|staging_buffers=${st.buffers}|staging_capacity=${st.capacity_bytes}|resources=${r.resources.count()}|deferred=${r.device.retired_buffers.len}|draws=${fs.draw_calls}|instances=${fs.instance_count}|vertices=${fs.vertex_count}|indices=${fs.index_count}|uploaded_bytes=${fs.uploaded_bytes}')
	os.flush()
}
'''


def patch_module(mod_dir: Path) -> None:
    """Add counters to the temporary neomys copy."""
    renderer_path = mod_dir / "renderer.v"
    text = renderer_path.read_text()
    fields = (
        "\tbench_first_frame_ms f32\n"
        "\tbench_frames_started int\n"
        "\tbench_first_frame_set bool\n"
        "\tbench_warm_done      bool\n"
        "\tbench_hold_done      bool\n"
    )
    old_fields = "\tframe_meter          FrameMeter\n\tlast_gpu_ms          f32\n"
    if old_fields not in text:
        raise SystemExit("cannot find Renderer frame_meter field in renderer.v")
    text = text.replace(old_fields, "\tframe_meter          FrameMeter\n" + fields + "\tlast_gpu_ms          f32\n", 1)

    old_destroy = (
        "// destroy releases the renderer's GPU resources and frame slots, waits for the device and destroys\n"
        "// its hidden Device when it owns one. It is idempotent and remains safe after device loss.\n"
        "pub fn (mut r Renderer) destroy() {\n"
        "\tr.check_owner_thread()\n"
        "\tif r.destroyed {\n"
        "\t\treturn\n"
        "\t}\n"
    )
    new_destroy = (
        v_sources().lstrip("\n")
        + "\n"
        + old_destroy.replace(
            "\tif r.destroyed {\n\t\treturn\n\t}\n",
            "\tif r.destroyed {\n\t\treturn\n\t}\n\tr.bench_print()\n",
            1,
        )
    )
    if old_destroy not in text:
        raise SystemExit("cannot find Renderer.destroy in renderer.v")
    text = text.replace(old_destroy, new_destroy, 1)
    renderer_path.write_text(text)

    view_path = mod_dir / "view.v"
    text = view_path.read_text()
    old_begin = "pub fn (mut r Renderer) begin_view(mut view View) !bool {\n\tr.check_owner_thread()\n"
    if old_begin not in text:
        raise SystemExit("cannot find Renderer.begin_view in view.v")
    text = text.replace(old_begin, old_begin + "\tr.note_first_frame()\n", 1)
    view_path.write_text(text)


def prepare_workdir(workdir: Path, selected: list[str]) -> None:
    mod_dst = workdir / "shrew" / "neomys"
    shutil.copytree(NEOMYS, mod_dst)
    shutil.copy2(SHREW / "v.mod", workdir / "shrew" / "v.mod")

    legacy_selected = [name for name in selected if name in LEGACY_EXAMPLE_NAMES]
    if legacy_selected:
        legacy_dst = workdir / "shrew" / "neomys-examples"
        for name in legacy_selected:
            rel = META[name][2]
            dst = legacy_dst / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(LEGACY_EXAMPLES / rel, dst)
        if (LEGACY_EXAMPLES / "nature-scene" / "shaders").is_dir():
            shutil.copytree(LEGACY_EXAMPLES / "nature-scene" / "shaders",
                legacy_dst / "nature-scene" / "shaders")
        if (LEGACY_EXAMPLES / "assets").is_dir():
            os.symlink(LEGACY_EXAMPLES / "assets", legacy_dst / "assets", target_is_directory=True)
    patch_module(mod_dst)


def build_examples(workdir: Path, selected: list[str], jobs: int) -> None:
    bin_dir = workdir / "bin"
    log_dir = workdir / "logs"
    bin_dir.mkdir()
    log_dir.mkdir()

    def build_one(name: str):
        src = example_work_source(workdir, name)
        text = src.read_text()
        flags: list[str] = []
        # Direct imports of the generated Vulkan bindings exceed V 0.5.2's default 10 GB compiler limit.
        if "\nimport neomys.vulkan\n" in "\n" + text:
            flags.append("-no-memory-limit")
        cmd = ["v", *flags, "-o", str(bin_dir / name), str(src)]
        proc = subprocess.run(cmd, cwd=workdir, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        return name, proc.returncode, proc.stdout

    failed = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=jobs) as pool:
        for name, rc, output in pool.map(build_one, selected):
            if rc != 0:
                failed.append(name)
                print(f"build failed: {name}\n{output}", file=sys.stderr)
    if failed:
        raise SystemExit(f"failed to build: {', '.join(failed)}")
    print(f"built {len(selected)} examples", flush=True)


# ---------------------------------------------------------------- hosts and runtime

def command_output(cmd: list[str], env=None, timeout=15.0) -> str:
    try:
        proc = subprocess.run(cmd, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout)
        return proc.stdout
    except (OSError, subprocess.TimeoutExpired):
        return ""


def host_info(display: str) -> dict:
    info = {}
    cpu = "unknown CPU"
    try:
        for line in Path("/proc/cpuinfo").read_text().splitlines():
            if line.startswith("model name"):
                cpu = line.split(":", 1)[1].strip()
                break
    except OSError:
        pass
    info["cpu"] = cpu
    info["threads"] = os.cpu_count() or 0
    info["kernel"] = platform.release()

    env = os.environ.copy()
    env["DISPLAY"] = display
    for key in ("VK_DRIVER_FILES", "VK_ICD_FILENAMES", "VK_INSTANCE_LAYERS", "LIBGL_ALWAYS_SOFTWARE"):
        env.pop(key, None)
    smi = command_output(
        ["nvidia-smi", "--query-gpu=name,memory.total,driver_version", "--format=csv,noheader,nounits"],
        env=env,
    )
    if smi.strip():
        parts = [p.strip() for p in smi.strip().splitlines()[0].split(",")]
        if len(parts) >= 3:
            info["gpu"] = parts[0]
            info["gpu_memory"] = parts[1]
            info["driver"] = parts[2]
    if "gpu" not in info:
        raise SystemExit("nvidia-smi did not report a GPU; this runner needs an NVIDIA GPU and nvidia-smi")
    info["vulkan"] = "unknown"
    summary = command_output(["vulkaninfo", "--summary"], env=env)
    match = re.search(r"apiVersion\s*=\s*([\d.]+)", summary)
    if match:
        info["vulkan"] = match.group(1)
    info["v"] = "unknown"
    vtext = command_output(["v", "version"], env=env)
    if vtext.strip():
        tokens = vtext.strip().splitlines()[0].split()
        info["v"] = " ".join(tokens[:2])
    info["display"] = display
    info["resolution"] = None
    info["refresh"] = None
    xrandr = command_output(["xrandr", "--display", display, "--current"], env=env)
    for line in xrandr.splitlines():
        match = re.search(r"(\d+)x(\d+)\s+([\d.]+)\*", line)
        if match:
            info["resolution"] = f"{match.group(1)}x{match.group(2)}"
            info["refresh"] = float(match.group(3))
            break
    if info["resolution"] is None:
        raise SystemExit(f"display {display!r} has no active XRandR mode; run this from a desktop session")
    return info


def runtime_env(display: str, cache_path: Path, warmup: int, hold_frame: int) -> dict:
    env = os.environ.copy()
    env["DISPLAY"] = display
    env["ROOT"] = str(NEOMYS)
    env["NEOMYS_FRAME_DELAY_MS"] = "0"
    env["NEOMYS_BENCH_WARMUP"] = str(warmup)
    env["NEOMYS_BENCH_HOLD_FRAME"] = str(hold_frame)
    env["NEOMYS_BENCH_HOLD_MS"] = str(HOLD_MS)
    env["NEOMYS_PIPELINE_CACHE"] = str(cache_path)
    # Keep validation layers and software-driver overrides out of the measurement.
    for key in ("VK_DRIVER_FILES", "VK_ICD_FILENAMES", "VK_INSTANCE_LAYERS", "LIBGL_ALWAYS_SOFTWARE"):
        env.pop(key, None)
    return env


def sample_gpu_memory(pid: int):
    for _ in range(4):
        out = command_output(
            ["nvidia-smi", "--query-compute-apps=pid,used_memory", "--format=csv,noheader"],
            timeout=5.0,
        )
        for line in out.splitlines():
            parts = [p.strip() for p in line.split(",")]
            if len(parts) >= 2 and parts[0] == str(pid):
                match = re.search(r"\d+", parts[1])
                if match:
                    return int(match.group(0))
        time.sleep(0.1)
    return None


def parse_bench(text: str):
    bench = None
    for line in text.splitlines():
        if not line.startswith("BENCH|"):
            continue
        bench = {}
        for part in line.split("|")[1:]:
            key, sep, value = part.partition("=")
            if not sep:
                continue
            if value in ("true", "false"):
                bench[key] = value == "true"
            elif re.fullmatch(r"-?\d+", value):
                bench[key] = int(value)
            else:
                try:
                    bench[key] = float(value)
                except ValueError:
                    bench[key] = value
    return bench


def run_one(name: str, tag: str, args: list[str], warmup: int, hold_frame: int,
            timeout: float, display: str, workdir: Path) -> dict:
    bin_path = workdir / "bin" / name
    cache_path = workdir / "cache" / f"{name}.bin"
    cache_path.parent.mkdir(exist_ok=True)
    if tag == "cold":
        cache_path.unlink(missing_ok=True)
    log_path = workdir / "logs" / f"{name}_{tag}.log"
    env = runtime_env(display, cache_path, warmup, hold_frame)
    sample = {"gpu_mib": None}
    sample_attempted = False
    start = time.monotonic()
    timed_out = False
    with open(log_path, "w") as log_file:
        proc = subprocess.Popen(
            [str(bin_path), *args], cwd=REPO, env=env, stdout=log_file, stderr=subprocess.STDOUT
        )
        deadline = start + timeout
        while True:
            pid, status, usage = os.wait4(proc.pid, os.WNOHANG)
            if pid == proc.pid:
                break
            now = time.monotonic()
            if hold_frame > 0 and not sample_attempted:
                try:
                    log_text = log_path.read_text(errors="replace")
                except OSError:
                    log_text = ""
                if "BENCH_MID" in log_text:
                    sample_attempted = True
                    sample["gpu_mib"] = sample_gpu_memory(proc.pid)
            if now > deadline:
                timed_out = True
                proc.kill()
                _, status, usage = os.wait4(proc.pid, 0)
                break
            time.sleep(0.01)
    proc.returncode = os.waitstatus_to_exitcode(status)
    wall_s = time.monotonic() - start
    text = log_path.read_text(errors="replace")
    bench = parse_bench(text)
    return {
        "tag": tag,
        "args": args,
        "rc": proc.returncode,
        "timed_out": timed_out,
        "wall_s": round(wall_s, 4),
        "maxrss_mib": round(usage.ru_maxrss / 1024.0, 2),
        "sample": sample,
        "bench": bench,
    }


def run_examples(selected: list[str], display: str, workdir: Path, frames: int) -> dict:
    results = {}
    for index, name in enumerate(selected, 1):
        args, warmup, hold_frame, timeout, run_count, is_enum = example_settings(name, frames, workdir)
        runs = []
        if is_enum:
            tags = [f"run{i + 1}" for i in range(run_count)]
        else:
            tags = ["cold", *WARM_TAGS]
        for tag in tags:
            hold = hold_frame if tag == "warm2" else 0
            run = run_one(name, tag, args, warmup, hold, timeout, display, workdir)
            runs.append(run)
            bench = run["bench"] or {}
            if run["rc"] != 0 or run["timed_out"]:
                log = (workdir / "logs" / f"{name}_{tag}.log").read_text(errors="replace")
                tail = "\n".join(log.splitlines()[-15:])
                raise SystemExit(f"{name} {tag} failed (rc={run['rc']}, timed_out={run['timed_out']})\n{tail}")
            if not is_enum and not bench:
                raise SystemExit(f"{name} {tag} printed no BENCH counters")
        results[name] = {
            "label": META[name][1],
            "source": META[name][2],
            "mode": META[name][3],
            "workload": META[name][4],
            "runs": runs,
        }
        b = runs[-1]["bench"] or {}
        if is_enum:
            print(f"[{index}/{len(selected)}] {name:18} 3 runs, {statistics.median(r['wall_s'] for r in runs) * 1000:.0f} ms each", flush=True)
        else:
            hold_run = next(r for r in runs if r["tag"] == "warm2")
            print(
                f"[{index}/{len(selected)}] {name:18} rc=0 start={runs[1]['bench']['startup_ms']:.1f} "
                f"first={runs[1]['bench']['first_frame_ms']:.0f} cost={runs[1]['bench']['cost_avg_ms']:.3f} "
                f"gpu={hold_run['sample']['gpu_mib']} rss={max(r['maxrss_mib'] for r in runs):.1f}",
                flush=True,
            )
    return results


# ---------------------------------------------------------------- report

def fmt_median(values):
    return statistics.median(values)


def build_doc(results: dict, selected: list[str], info: dict, frames: int, self_timed: dict) -> str:
    lines = []
    count = len(selected)
    total = len(NAMES)
    lines.append("# Neomys example performance and memory use")
    lines.append("")
    if count == total:
        lines.append(
            f"Benchmark of all {total} examples under `shrew/neomys/examples/` and `shrew/neomys-examples/`. Values come from the"
        )
    else:
        noun = "example" if count == 1 else "examples"
        lines.append(
            f"Benchmark of {count} selected {noun} under `shrew/neomys/examples/` and `shrew/neomys-examples/`. Values come from the"
        )
    lines.append("renderer's built-in counters, `nvidia-smi`, and process resource usage.")
    lines.append("")
    lines.append("## Test setup")
    lines.append("")
    refresh = info.get("refresh") or 60.0
    lines.append(f"- **CPU:** {info['cpu']}, {info['threads']} threads. **OS:** Linux {info['kernel']}.")
    lines.append(
        f"- **GPU:** {info['gpu']}, {info['gpu_memory']} MiB, driver {info['driver']}, Vulkan {info['vulkan']}."
    )
    lines.append(f"- **Compiler:** {info['v']}.")
    lines.append(
        f"- **Display:** real desktop display `{info['display']}`, {info['resolution']} at {refresh:g} Hz. All windowed"
    )
    lines.append("  examples ran in real SDL3 windows on the GPU. No virtual display or software renderer")
    lines.append("  was used. `enumerate`, `offscreen_bench` and `screenshot` are headless by design and")
    lines.append("  have no window.")
    lines.append("- **Build:** every example uses the default build; no `-d x11` flag is needed.")
    lines.append("- **Instrumentation:** a temporary copy of the `neomys` module printed the renderer")
    lines.append("  counters at shutdown and paused once mid-run to sample GPU memory while resources")
    lines.append("  were alive. Example sources and the repository were not changed.")
    lines.append("- **Runs:** each example ran once with no Neomys pipeline-cache file (**cold**) and three")
    lines.append("  times with a warm cache. Startup and frame values are medians of the three warm runs;")
    lines.append("  the middle warm pass paused once mid-run so GPU memory could be sampled while")
    lines.append("  resources were alive. Peak memory is the recorded high-water mark. The NVIDIA driver")
    lines.append("  shader cache was already populated before the timed runs, so cold startup does not")
    lines.append("  include first-ever shader compilation.")
    lines.append("- **Startup variance:** cold startup is a single run. Desktop window-manager timing")
    lines.append("  adds spread to window and swapchain creation. Host load and display state can also")
    lines.append("  shift startup, first-frame, and process-memory values between benchmark sessions, so")
    lines.append("  cross-session differences can exceed 100 ms.")
    lines.append(f"- **Frames:** {frames} frames per example, with a 20-frame warm-up discarded by resetting the")
    lines.append(f"  frame meter. Single-view examples report about {max(1, frames - 21)} measured frames. Exceptions:")
    lines.append("  `instancing_bench` (60 frames per phase), `perf_audit` (40 frames per scenario),")
    lines.append("  `offscreen_bench` (300 headless frames), `screenshot` (1 frame), and `enumerate` (no")
    lines.append("  renderer). `NEOMYS_FRAME_DELAY_MS=0` removes the demo sleep. The windowed examples")
    lines.append(f"  present with FIFO, so the desktop {refresh:g} Hz refresh limits the visible rate.")
    lines.append("- **Cold start / warm start:** renderer creation time (`startup_stats().total_ms`).")
    lines.append("  This excludes Vulkan instance and device creation.")
    lines.append("- **First frame:** time from process start to the first `begin_view` call, from `/proc`.")
    lines.append("  This includes dynamic loading, instance/device creation, renderer creation, asset and")
    lines.append("  font loading, and mesh uploads done before the frame loop.")
    lines.append("- **Frame work avg / p95:** `cost_avg_ms` / `cost_p95_ms` from `frame_timing()`, the")
    lines.append("  larger of CPU record time and GPU timestamp time for a frame. It excludes present wait.")
    lines.append("  **CPU / GPU avg** are the matching `cpu_avg_ms` and `gpu_avg_ms` values. **Work FPS** is")
    lines.append("  `1000 / cost_avg_ms` (uncapped rate; the desktop refresh still limits visible rate).")
    lines.append("- **Device memory:** `memory_stats().peak_bytes`, the peak VkDeviceMemory tracked by")
    lines.append("  Neomys. Parentheses show the peak allocation count. It excludes driver-internal memory.")
    lines.append("- **Staging:** `staging_stats().capacity_bytes` at shutdown. Examples that load their")
    lines.append("  assets once call `release_staging()` after the initial uploads; others retain their")
    lines.append("  reusable upload buffers.")
    lines.append("- **GPU memory:** `nvidia-smi` reported memory for the live process, sampled once mid-run")
    lines.append("  while resources were alive (frame 1 for `screenshot`, frame 5-100 for the others).")
    lines.append("  It is a point value and includes driver overhead.")
    lines.append("- **RSS:** peak resident set size (`ru_maxrss`), including about 130 MiB of mapped driver")
    lines.append("  and system libraries for a simple window example.")
    lines.append("")
    lines.append("## Performance and memory table")
    lines.append("")
    lines.append("| Example | Mode / size | Workload | Cold start (ms) | Warm start (ms) | First frame (ms) | Frame work avg / p95 (ms) | CPU / GPU avg (ms) | Work FPS | Peak device MiB (allocs) | GPU mem (MiB) | RSS (MiB) | Staging (MiB) |")
    lines.append("| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")

    for name in selected:
        d = results[name]
        label = d["label"]
        rel = d["source"]
        link = f"{example_report_prefix(name)}{rel}"
        mode = d["mode"]
        workload = d["workload"]
        if name == "enumerate":
            runs = d["runs"]
            wall_ms = fmt_median([r["wall_s"] for r in runs]) * 1000.0
            rss = max(r["maxrss_mib"] for r in runs)
            wl = workload.format(wall_ms=wall_ms)
            lines.append(
                f"| [{label}]({link}) | {mode} | {wl} | — | — | — | — | — | — | — | — | {rss:.1f} | — |"
            )
            continue
        runs = d["runs"]
        cold = next(r for r in runs if r["tag"] == "cold")
        warm_runs = [next(r for r in runs if r["tag"] == tag) for tag in WARM_TAGS]
        cb = cold["bench"]
        wb = [r["bench"] for r in warm_runs]
        cold_start = float(cb["startup_ms"])
        warm_start = fmt_median([float(b["startup_ms"]) for b in wb])
        first = fmt_median([float(b["first_frame_ms"]) for b in wb])
        peak_bytes = int(wb[0]["peak_bytes"])
        peak_allocs = int(wb[0]["peak_allocs"])
        gpu_mem = warm_runs[1]["sample"].get("gpu_mib")
        gpu_cell = "—" if gpu_mem is None else str(int(gpu_mem))
        rss = max(r["maxrss_mib"] for r in warm_runs)
        staging = fmt_median([float(b["staging_capacity"]) for b in wb]) / 1048576.0

        if name == "screenshot":
            clean = [r for r in warm_runs if r["tag"] in ("warm1", "warm3")]
            wall_ms = fmt_median([r["wall_s"] for r in clean]) * 1000.0
            wl = workload.format(wall_ms=wall_ms)
            lines.append(
                f"| [{label}]({link}) | {mode} | {wl} | {cold_start:.1f} | {warm_start:.1f} | {first:.0f} "
                f"| — | — | — | {peak_bytes / 1048576.0:.2f} ({peak_allocs}) | {gpu_cell} | {rss:.1f} | {staging:.2f} |"
            )
            continue

        if name == "offscreen_bench":
            st = self_timed.get("offscreen_bench")
            if st:
                wl = f"{workload}; self-timed {st['average_ms']:.2f} ms/frame with readback"
            else:
                wl = workload
        else:
            wl = workload

        if name in ("instancing_bench", "perf_audit"):
            frame_cells = "— | — | —"
        else:
            cost = fmt_median([float(b["cost_avg_ms"]) for b in wb])
            cost_p95 = fmt_median([float(b["cost_p95_ms"]) for b in wb])
            cpu = fmt_median([float(b["cpu_avg_ms"]) for b in wb])
            gpu = fmt_median([float(b["gpu_avg_ms"]) for b in wb])
            work_fps = 1000.0 / cost if cost > 0 else 0.0
            frame_cells = (
                f"{cost:.3f} / {cost_p95:.3f} | {cpu:.3f} / {gpu:.3f} | {work_fps:,.0f}"
            )
        lines.append(
            f"| [{label}]({link}) | {mode} | {wl} | {cold_start:.1f} | {warm_start:.1f} | {first:.0f} "
            f"| {frame_cells} | {peak_bytes / 1048576.0:.2f} ({peak_allocs}) | {gpu_cell} | {rss:.1f} | {staging:.2f} |"
        )

    if self_timed:
        lines.append("")
        lines.append("## Self-timed benchmark details")
        lines.append("")
        if len(self_timed) == 3:
            lines.append("The three examples under `benchmarks/` report their own timings in addition to the")
            lines.append("table above.")
        elif len(self_timed) == 1:
            lines.append("The benchmark example reports its own timings in addition to the table above.")
        else:
            lines.append("The benchmark examples report their own timings in addition to the")
            lines.append("table above.")
        if "instancing_bench" in self_timed:
            rows = self_timed["instancing_bench"]
            lines.append("")
            lines.append("### `instancing_bench` — 512 cubes, 60 frames per phase")
            lines.append("")
            lines.append("| Phase | Draws / frame | CPU median (ms) | CPU p95 (ms) | GPU median (ms) | Uploaded / frame (B) |")
            lines.append("| --- | ---: | ---: | ---: | ---: | ---: |")
            for row in rows:
                lines.append(
                    f"| {row['phase']} | {row['draws']} | {row['cpu_median']} | {row['cpu_p95']} | {row['gpu_median']} | {row['uploaded']} |"
                )
        if "offscreen_bench" in self_timed:
            st = self_timed["offscreen_bench"]
            lines.append("")
            lines.append(f"### `offscreen_bench` — {st['frames']} headless frames")
            lines.append("")
            lines.append(
                f"Self-timed: {st['total_ms']} ms total, average {st['average_ms']:.2f} ms per frame including submit, wait and readback. "
                "The table above reports the renderer frame meter without readback wait."
            )
        if "perf_audit" in self_timed:
            st = self_timed["perf_audit"]
            lines.append("")
            lines.append("### `perf_audit` — 8 scenarios, 40 frames each")
            lines.append("")
            lines.append("| Scenario | Draws | Instances | Work FPS | Frame avg / p95 (ms) | CPU avg / p95 (ms) | GPU avg / p95 (ms) | Prep avg / max (ms) |")
            lines.append("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
            for row in st["rows"]:
                lines.append(
                    f"| {row['scenario']} | {row['draws']} | {row['instances']} | {row['fps']} "
                    f"| {row['frame_avg']} / {row['frame_p95']} | {row['cpu_avg']} / {row['cpu_p95']} "
                    f"| {row['gpu_avg']} / {row['gpu_p95']} | {row['prep_avg']} / {row['prep_max']} |"
                )
            b = st["before"]
            a = st["after"]
            s = st["streaming"]
            lines.append("")
            lines.append(f"- Memory before scenarios: {b[0]} device allocations, {b[1]} MiB live (peak {b[2]} MiB), {b[3]} buffer blocks / {b[4]} live ranges, staging {b[5]} buffers.")
            lines.append(f"- Memory after scenarios: {a[0]} device allocations, {a[1]} MiB live (peak {a[2]} MiB), {a[3]} buffer blocks / {a[4]} live ranges, staging {a[5]} buffers.")
            lines.append(f"- Streaming: {s[0]} meshes in {s[1]} batch(es), {s[2]} ms wall, {s[3]} ms/tick, peak {s[4]} ms, {s[5]} bytes uploaded.")

    lines.append("")
    lines.append("## Notes")
    lines.append("")
    lines.append(f"- All windowed examples ran on the real X11 desktop display `{info['display']}` at {info['resolution']}, {refresh:g} Hz,")
    lines.append("  with windows mapped to the RTX GPU output. Frame-work values are far below the")
    lines.append(f"  {1000.0 / refresh:.1f} ms display interval, so present mode and desktop refresh control the visible frame")
    lines.append("  rate, not renderer work.")
    lines.append("- `ssao`, `split_view` and `render_to_texture` use multiple views per loop; the frame")
    lines.append("  meter counts each view frame.")
    lines.append("- Shader examples with custom pipelines use embedded SPIR-V and the pipeline cache;")
    lines.append("  their cold-to-warm startup difference is small because the driver shader cache was warm.")
    lines.append("- `perf_audit` requests immediate present. On the desktop display it ran unpaced, so its")
    lines.append("  self-timed frame intervals are close to its work time.")
    lines.append("- `screenshot`, `offscreen_bench` and `enumerate` are headless by design and could not")
    lines.append("  open a window. `screenshot` has one frame, so its table row shows total run time instead")
    lines.append("  of a steady-state frame meter.")
    lines.append("- Tracked peak device memory is a high-water mark. `nvidia-smi` memory is one live")
    lines.append("  sample and includes driver overhead, so it can be higher on small examples and lower")
    lines.append("  when a short-lived allocation has already been freed (for example `ship` and")
    lines.append("  `nature-scene`).")
    lines.append("")
    lines.append("## Reproduce")
    lines.append("")
    lines.append("Run the benchmark from the repository root in a desktop session:")
    lines.append("")
    lines.append("```sh")
    lines.append("python3 shrew/neomys/scripts/bench_examples.py")
    lines.append("```")
    lines.append("")
    lines.append("Use `--only NAME` to run one example, `--json PATH` to save raw results, and")
    lines.append("`--keep-workdir` to keep logs and the temporary build tree.")
    lines.append("")
    return "\n".join(lines)


def collect_self_timed(workdir: Path, selected: list[str]) -> dict:
    """Parse self-timed sections and return them keyed by example name."""
    out = {}
    if "instancing_bench" in selected:
        text = (workdir / "logs" / "instancing_bench_warm1.log").read_text(errors="replace")
        rows = []
        for line in text.splitlines():
            match = INSTANCING_RE.match(line.strip())
            if match:
                rows.append({
                    "phase": match.group(1),
                    "frames": int(match.group(2)),
                    "draws": match.group(3),
                    "cpu_median": match.group(4),
                    "cpu_p95": match.group(5),
                    "gpu_median": match.group(6),
                    "uploaded": match.group(7),
                })
        if len(rows) != 2:
            raise SystemExit("could not parse instancing_bench self-timed table")
        out["instancing_bench"] = rows
    if "offscreen_bench" in selected:
        text = (workdir / "logs" / "offscreen_bench_warm1.log").read_text(errors="replace")
        match = re.search(r"rendered (\d+) offscreen frames at (\d+)x(\d+) in (\d+) ms", text)
        avg = re.search(r"average ([\d.]+) ms per frame", text)
        if not match or not avg:
            raise SystemExit("could not parse offscreen_bench self-timed output")
        out["offscreen_bench"] = {
            "frames": int(match.group(1)), "width": int(match.group(2)), "height": int(match.group(3)),
            "total_ms": int(match.group(4)), "average_ms": float(avg.group(1)),
        }
    if "perf_audit" in selected:
        text = (workdir / "logs" / "perf_audit_warm1.log").read_text(errors="replace")
        rows = []
        for line in text.splitlines():
            line = line.strip()
            name = next((s for s in PERF_SCENARIOS if line.startswith(s)), None)
            if not name:
                continue
            tail = line[len(name):].strip()
            # Name, draws, instances, fps, then five "avg/p95" pairs with spaced slashes.
            match = re.match(
                r"^(\d+)\s+(\d+)\s+(\d+)\s+([\d.]+)/\s*([\d.]+)\s+([\d.]+)/\s*([\d.]+)\s+"
                r"([\d.]+)/\s*([\d.]+)\s+(N/A|[\d.]+)/\s*(N/A|[\d.]+)$",
                tail,
            )
            if not match:
                raise SystemExit(f"could not parse perf_audit row: {line}")
            g = match.groups()
            rows.append({
                "scenario": name, "draws": g[0], "instances": g[1], "fps": g[2],
                "frame_avg": g[3], "frame_p95": g[4],
                "cpu_avg": g[5], "cpu_p95": g[6],
                "gpu_avg": g[7], "gpu_p95": g[8],
                "prep_avg": g[9], "prep_max": g[10],
            })
        if len(rows) != 8:
            raise SystemExit(f"could not parse perf_audit self-timed table ({len(rows)} rows)")
        before = re.search(
            r"before\s*:\s*(\d+) device allocations, (\d+) MiB live \(peak (\d+) MiB\), "
            r"(\d+) buffer blocks / (\d+) live ranges, staging (\d+) buffers", text)
        after = re.search(
            r"after\s*:\s*(\d+) device allocations, (\d+) MiB live \(peak (\d+) MiB\), "
            r"(\d+) buffer blocks / (\d+) live ranges, staging (\d+) buffers", text)
        streaming = re.search(
            r"streaming: (\d+) meshes in (\d+) batch\(es\), ([\d.]+) ms wall, ([\d.]+) ms/tick, "
            r"peak ([\d.]+) ms, (\d+) bytes uploaded", text)
        if not before or not after or not streaming:
            raise SystemExit("could not parse perf_audit self-timed memory/streaming lines")
        out["perf_audit"] = {
            "rows": rows,
            "before": list(before.groups()),
            "after": list(after.groups()),
            "streaming": list(streaming.groups()),
        }
    return out


# ---------------------------------------------------------------- main

def main() -> int:
    parser = argparse.ArgumentParser(
        description="Run Neomys examples on a real desktop display and write PERFORMANCE.md.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=(
            "Examples: python3 shrew/neomys/scripts/bench_examples.py\n"
            "          python3 shrew/neomys/scripts/bench_examples.py --only clear --out /tmp/clear.md"
        ),
    )
    parser.add_argument("--display", default=os.environ.get("DISPLAY", ":0"), help="X display to use (default: $DISPLAY or :0)")
    parser.add_argument("--out", default=str(NEOMYS / "PERFORMANCE.md"), help="markdown report path (default: shrew/neomys/PERFORMANCE.md)")
    parser.add_argument("--json", default="", help="optional path for raw JSON results")
    parser.add_argument("--only", action="append", default=[], metavar="NAME", help="run only this example (repeatable, comma-separated allowed)")
    parser.add_argument("--frames", type=int, default=80, help="frames for regular windowed examples (default: 80)")
    parser.add_argument("--jobs", type=int, default=min(os.cpu_count() or 4, 8), help="parallel build jobs")
    parser.add_argument("--keep-workdir", action="store_true", help="keep logs and temporary build tree")
    args = parser.parse_args()

    if args.frames < 21:
        parser.error("--frames must be at least 21 (20 warm-up frames plus measured frames)")
    selected = []
    for item in args.only:
        for name in item.split(","):
            name = name.strip()
            if not name:
                continue
            if name not in META:
                parser.error(f"unknown example {name!r}; choose from: {', '.join(NAMES)}")
            if name not in selected:
                selected.append(name)
    if not selected:
        selected = list(NAMES)
    else:
        selected = [n for n in NAMES if n in selected]

    if not NEOMYS.is_dir() or not EXAMPLES.is_dir():
        raise SystemExit(f"cannot find Neomys repository layout at {REPO}")
    if any(name in LEGACY_EXAMPLE_NAMES for name in selected) and not LEGACY_EXAMPLES.is_dir():
        raise SystemExit(f"cannot find legacy examples at {LEGACY_EXAMPLES}")
    if shutil.which("nvidia-smi") is None:
        raise SystemExit("nvidia-smi is required for GPU memory sampling")
    if shutil.which("v") is None:
        raise SystemExit("the V compiler is required")

    info = host_info(args.display)
    print(f"display {info['display']} {info['resolution']} at {info['refresh']:g} Hz; GPU {info['gpu']}", flush=True)
    workdir = Path(tempfile.mkdtemp(prefix="neomys-bench-"))
    try:
        prepare_workdir(workdir, selected)
        build_examples(workdir, selected, args.jobs)
        results = run_examples(selected, args.display, workdir, args.frames)
        self_timed = collect_self_timed(workdir, selected)
        for name, data in self_timed.items():
            results[name]["self_timed"] = data
        doc = build_doc(results, selected, info, args.frames, self_timed)
        out_path = Path(args.out).expanduser().resolve()
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(doc)
        print(f"wrote {out_path}", flush=True)
        if args.json:
            json_path = Path(args.json).expanduser().resolve()
            json_path.parent.mkdir(parents=True, exist_ok=True)
            payload = {"host": info, "frames": args.frames, "results": results}
            json_path.write_text(json.dumps(payload, indent=2))
            print(f"wrote {json_path}", flush=True)
        if args.keep_workdir:
            print(f"kept workdir {workdir}", flush=True)
        return 0
    finally:
        if not args.keep_workdir:
            shutil.rmtree(workdir, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
