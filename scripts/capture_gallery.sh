#!/usr/bin/env bash
# Capture a visual gallery of the example and test suites.
#
# Examples run on a private Xvfb display and are captured with ImageMagick's `import`. The test suite
# runs normally with NEOMYS_CAPTURE_DIR, which makes every test keep its first non-black readback from
# a frame that recorded draws as a PPM without changing assertions. The output is PNG plus contact sheets and a
# manifest. Nothing is captured from the developer's real display.
#
# Usage:
#   scripts/capture_gallery.sh                 # examples + tests, screenshots/
#   scripts/capture_gallery.sh /tmp/gallery    # choose output directory
#   scripts/capture_gallery.sh screenshots tests
#   scripts/capture_gallery.sh screenshots examples
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
REPO="$(cd "$ROOT/.." && pwd -P)"
EXAMPLES="$(cd "$ROOT/examples" && pwd -P)"
LEGACY_EXAMPLES=""
if [ -d "$ROOT/../neomys-examples" ]; then
	LEGACY_EXAMPLES="$(cd "$ROOT/../neomys-examples" && pwd -P)"
fi
# The screenshot gallery lives inside this module, next to the examples and docs.
DEFAULT_OUT="$ROOT/screenshots"
OUT="${1:-$DEFAULT_OUT}"
MODE="${2:-all}"
BIN="${TMPDIR:-/tmp}/neomys-gallery"
# Build logs and intermediate test PPMs stay in the temp folder so the published gallery stays small.
RAW="${NEOMYS_GALLERY_RAW:-$BIN/raw}"
JOBS="${NEOMYS_GALLERY_JOBS:-6}"
export VK_DRIVER_FILES="${VK_DRIVER_FILES:-/usr/share/vulkan/icd.d/lvp_icd.json}"
export VK_INSTANCE_LAYERS="${VK_INSTANCE_LAYERS:-VK_LAYER_KHRONOS_validation}"
export VK_LOADER_DEBUG="${VK_LOADER_DEBUG:-error}"
export LIBGL_ALWAYS_SOFTWARE=1

if [ ! -f "$VK_DRIVER_FILES" ]; then
	echo "error: no Vulkan ICD at $VK_DRIVER_FILES" >&2
	exit 1
fi
command -v Xvfb >/dev/null || { echo "error: Xvfb is required" >&2; exit 1; }
command -v xdotool >/dev/null || { echo "error: xdotool is required" >&2; exit 1; }
command -v import >/dev/null || { echo "error: ImageMagick import is required" >&2; exit 1; }
command -v magick >/dev/null || { echo "error: ImageMagick magick is required" >&2; exit 1; }

mkdir -p "$OUT/examples" "$OUT/tests" "$RAW/logs" "$RAW/examples" "$BIN"

xvfb_pid=""
display=""
app_pid=""
cleanup() {
	if [ -n "$app_pid" ]; then
		kill "$app_pid" 2>/dev/null || true
		wait "$app_pid" 2>/dev/null || true
		app_pid=""
	fi
	if [ -n "$xvfb_pid" ]; then
		kill "$xvfb_pid" 2>/dev/null || true
		wait "$xvfb_pid" 2>/dev/null || true
		xvfb_pid=""
	fi
}
trap cleanup EXIT INT TERM

start_xvfb() {
	local n
	for n in $(seq 120 220); do
		if [ -e "/tmp/.X${n}-lock" ] || [ -S "/tmp/.X11-unix/X${n}" ]; then
			continue
		fi
		Xvfb ":$n" -screen 0 1600x1000x24 -nolisten tcp >"$RAW/logs/xvfb.log" 2>&1 &
		xvfb_pid=$!
		for _ in $(seq 1 100); do
			if [ -S "/tmp/.X11-unix/X${n}" ]; then
				display=":$n"
				export DISPLAY="$display"
				return 0
			fi
			if ! kill -0 "$xvfb_pid" 2>/dev/null; then
				break
			fi
			sleep 0.02
		done
		cleanup
	done
	echo "error: could not start Xvfb" >&2
	return 1
}

window_id() {
	local wanted="$1"
	local wid name
	for wid in $(xdotool search --onlyvisible --name 'neomys' 2>/dev/null || true); do
		name="$(xdotool getwindowname "$wid" 2>/dev/null || true)"
		if [ "$name" = "$wanted" ]; then
			printf '%s\n' "$wid"
			return 0
		fi
	done
	return 1
}

# wait_and_capture <title> <output.png> <timeout-seconds> <settle-seconds>
wait_and_capture() {
	local title="$1" output="$2" timeout="$3" settle="$4"
	local deadline=$((SECONDS + timeout))
	local wid=""
	while [ "$SECONDS" -lt "$deadline" ]; do
		if wid="$(window_id "$title")"; then
			break
		fi
		if [ -n "$app_pid" ] && ! kill -0 "$app_pid" 2>/dev/null; then
			return 1
		fi
		sleep 0.02
	done
	[ -n "$wid" ] || return 1
	sleep "$settle"
	# Stop the process while its X window is read so an animating or one-frame example cannot
	# change or disappear between window lookup and capture.
	if [ -n "$app_pid" ] && kill -0 "$app_pid" 2>/dev/null; then
		kill -STOP "$app_pid" 2>/dev/null || true
	fi
	if timeout 8 env DISPLAY="$display" import -window "$wid" "$output" 2>/dev/null; then
		return 0
	fi
	# A stopped client can leave ImageMagick waiting on a window grab. Fall back to the root
	# capture and crop the window rectangle, which does not depend on the client being scheduled.
	local geometry x y width height
	geometry="$(DISPLAY="$display" xdotool getwindowgeometry --shell "$wid" 2>/dev/null || true)"
	eval "$geometry"
	if [ -n "${WIDTH:-}" ] && [ -n "${HEIGHT:-}" ]; then
		if timeout 8 env DISPLAY="$display" import -window root "$RAW/root-capture.png" 2>/dev/null; then
			if timeout 8 magick "$RAW/root-capture.png" -crop "${WIDTH}x${HEIGHT}+${X:-0}+${Y:-0}" +repage "$output"; then
				return 0
			fi
		fi
	fi
	return 1
}

stop_app() {
	if [ -n "$app_pid" ]; then
		kill -CONT "$app_pid" 2>/dev/null || true
		kill "$app_pid" 2>/dev/null || true
		wait "$app_pid" 2>/dev/null || true
		app_pid=""
	fi
}

build_sources() {
	local failures="$RAW/build-failures"
	: >"$failures"
	local running=0
	local name root rel source
	while IFS='|' read -r name root rel; do
		[ -n "$name" ] || continue
		source="$root/$rel"
		while [ "$running" -ge "$JOBS" ]; do
			wait -n || true
			running=$((running - 1))
		done
		(
			flags=()
			# Windowed examples use SDL3; the example builds need no -d x11 flag.
			# Direct imports of the generated Vulkan bindings exceed V 0.5.2's default 10 GB compiler limit.
			if grep -q '^import neomys\.vulkan$' "$source"; then
				flags+=(-no-memory-limit)
			fi
			if ! v "${flags[@]}" -o "$BIN/$name" "$source" >"$RAW/logs/build-$name.log" 2>&1; then
				echo "$name" >>"$failures"
			fi
		) &
		running=$((running + 1))
	done
	wait
	if [ -s "$failures" ]; then
		echo "error: failed to build: $(tr '\n' ' ' <"$failures")" >&2
		exit 1
	fi
}

# name|root|source for every example. Most sources live under examples/; the nature scene and
# ship viewer stay in the sibling neomys-examples/. The windowed ones are captured below; the
# headless ones are handled separately so the manifest is explicit about what has no window.
example_sources() {
	local root name rel
	while IFS='|' read -r name rel; do
		case "$name" in
			nature-scene | ship) root="$LEGACY_EXAMPLES" ;;
			*) root="$EXAMPLES" ;;
		esac
		printf '%s|%s|%s\n' "$name" "$root" "$rel"
	done <<'EOF'
blackhole|shaders/blackhole.v
clear|basics/clear.v
colored_lights|lighting/colored_lights.v
compute_particles|compute/compute_particles.v
custom_shader|shaders/custom_shader.v
diagnostics_hud|rendering/diagnostics_hud.v
dynamic_shadows|shadows/dynamic_shadows.v
enumerate|basics/enumerate.v
font_quality|basics/font_quality.v
gi_room|lighting/gi_room.v
gpu_culled_cubes|compute/gpu_culled_cubes.v
graph_particles|compute/graph_particles.v
indirect_cubes|rendering/indirect_cubes.v
instanced_cubes|rendering/instanced_cubes.v
instancing_bench|benchmarks/instancing_bench.v
lighting|lighting/lighting.v
lit_cubes|rendering/lit_cubes.v
mandelbrot|shaders/mandelbrot.v
model_viewer|pbr/model_viewer.v
msaa_scene|rendering/msaa_scene.v
nature-scene|nature-scene/main.v
offscreen_bench|benchmarks/offscreen_bench.v
perf_audit|benchmarks/perf_audit.v
picking|rendering/picking.v
quad_batch|basics/quad_batch.v
render_to_texture|rendering/render_to_texture.v
rotating_cubes|basics/rotating_cubes.v
screenshot|rendering/screenshot.v
sdl_clear|basics/sdl_clear.v
shadow_cubes|shadows/shadow_cubes.v
ship|pbr/ship.v
sprite_instances|rendering/sprite_instances.v
split_view|rendering/split_view.v
ssao|lighting/ssao.v
streaming_assets|pbr/streaming_assets.v
text|basics/text.v
textured_cubes|rendering/textured_cubes.v
transparent_cubes|rendering/transparent_cubes.v
tree_shadows|shadows/tree_shadows.v
triangle|basics/triangle.v
EOF
}

capture_example() {
	local name="$1" title="$2" settle="$3" timeout="$4"
	shift 4
	local args=("$@")
	local log="$RAW/logs/example-$name.log"
	local err="$RAW/logs/example-$name.err"
	: >"$log"
	: >"$err"
	# Examples resolve their own assets relative to the source file, but run them from the repository
	# parent anyway so a capture matches what a hand-run from the documented directory does.
	( cd "$REPO" && "$BIN/$name" "${args[@]}" ) >"$log" 2>"$err" &
	app_pid=$!
	if wait_and_capture "$title" "$OUT/examples/$name.png" "$timeout" "$settle"; then
		stop_app
		if [ -s "$err" ]; then
			echo "WARN example $name wrote stderr:" >&2
			cat "$err" >&2
		fi
		return 0
	fi
	stop_app
	echo "FAIL capture example: $name (title '$title')" >&2
	[ -s "$err" ] && cat "$err" >&2
	return 1
}

capture_examples() {
	local failed=0
	rm -f "$OUT"/examples/*.png
	capture_example blackhole 'neomys black hole' 2.0 30 100000 || failed=$((failed + 1))
	capture_example clear 'neomys clear' 0.4 15 600 || failed=$((failed + 1))
	capture_example compute_particles 'neomys compute particles' 0.8 20 300 || failed=$((failed + 1))
	capture_example custom_shader 'neomys custom shader' 0.8 20 300 || failed=$((failed + 1))
	capture_example diagnostics_hud 'neomys diagnostics hud' 0.8 20 300 || failed=$((failed + 1))
	capture_example font_quality 'neomys font quality' 0.8 20 300 || failed=$((failed + 1))
	capture_example colored_lights 'neomys colored lights' 1.6 30 300 || failed=$((failed + 1))
	capture_example dynamic_shadows 'neomys dynamic shadows' 1.6 30 300 || failed=$((failed + 1))
	capture_example gi_room 'neomys GI room - G GI  I debug' 2.0 45 600 || failed=$((failed + 1))
	capture_example gpu_culled_cubes 'neomys GPU culling' 0.8 20 300 || failed=$((failed + 1))
	capture_example graph_particles 'neomys graph particles' 0.8 20 300 || failed=$((failed + 1))
	capture_example indirect_cubes 'neomys indirect cubes' 0.8 20 300 || failed=$((failed + 1))
	capture_example instanced_cubes 'neomys instanced cubes' 0.8 20 300 || failed=$((failed + 1))
	capture_example instancing_bench 'neomys instancing bench' 0.8 20 120 || failed=$((failed + 1))
	capture_example lighting 'neomys lighting' 1.2 25 300 || failed=$((failed + 1))
	capture_example lit_cubes 'neomys lit cubes' 0.8 20 300 || failed=$((failed + 1))
	capture_example mandelbrot 'neomys mandelbrot' 2.5 30 300 || failed=$((failed + 1))
	capture_example model_viewer 'neomys model viewer' 1.2 30 300 || failed=$((failed + 1))
	capture_example msaa_scene 'neomys msaa scene' 0.8 20 300 || failed=$((failed + 1))
	capture_example nature-scene 'neomys stylized nature' 8.0 90 --phase=0.34 900 || failed=$((failed + 1))
	capture_example perf_audit 'neomys performance audit' 1.0 20 90 || failed=$((failed + 1))
	capture_example picking 'neomys picking' 0.8 20 300 || failed=$((failed + 1))
	capture_example quad_batch 'neomys quad batch' 0.8 20 300 || failed=$((failed + 1))
	capture_example render_to_texture 'neomys render to texture' 0.8 20 300 || failed=$((failed + 1))
	capture_example rotating_cubes 'neomys rotating cubes' 0.8 20 300 || failed=$((failed + 1))
	capture_example sdl_clear 'neomys SDL3 clear' 0.8 20 300 || failed=$((failed + 1))
	capture_example shadow_cubes 'neomys shadow cubes' 0.8 20 300 || failed=$((failed + 1))
	capture_example ship 'neomys ship viewer - A/D orbit  +/- zoom  Space pause' 5.0 90 600 || failed=$((failed + 1))
	capture_example sprite_instances 'neomys instanced sprites' 0.8 20 300 || failed=$((failed + 1))
	capture_example split_view 'neomys split view' 0.8 20 300 || failed=$((failed + 1))
	capture_example ssao 'neomys ssao' 1.2 25 300 || failed=$((failed + 1))
	capture_example streaming_assets 'neomys streaming assets' 0.4 30 600 || failed=$((failed + 1))
	capture_example text 'neomys text' 0.8 20 300 || failed=$((failed + 1))
	capture_example textured_cubes 'neomys textured cubes' 0.8 20 300 || failed=$((failed + 1))
	capture_example transparent_cubes 'neomys transparent cubes' 0.8 20 300 || failed=$((failed + 1))
	capture_example triangle 'neomys triangle' 0.8 20 300 || failed=$((failed + 1))
	capture_example tree_shadows 'neomys tree shadows' 1.8 40 300 || failed=$((failed + 1))

	# Headless examples: one writes a PPM frame; two terminal-only examples become output cards.
	if ( cd "$REPO" && "$BIN/screenshot" "$RAW/examples/screenshot.ppm" ) >"$RAW/logs/example-screenshot.log" 2>"$RAW/logs/example-screenshot.err"; then
		magick "$RAW/examples/screenshot.ppm" "$OUT/examples/screenshot.png"
	else
		echo "FAIL capture example: screenshot" >&2
		failed=$((failed + 1))
	fi
	if ( cd "$REPO" && "$BIN/enumerate" ) >"$RAW/logs/example-enumerate.log" 2>"$RAW/logs/example-enumerate.err"; then
		if ! python3 "$ROOT/scripts/render_terminal_card.py" \
			--title 'enumerate · Vulkan device report' \
			--command './enumerate' \
			--log "$RAW/logs/example-enumerate.log" \
			--output "$OUT/examples/enumerate.png" \
			--clean enumerate \
			--accent '#5ec8ff' >/dev/null; then
			echo "FAIL capture example: enumerate card" >&2
			failed=$((failed + 1))
		fi
	else
		echo "FAIL capture example: enumerate" >&2
		failed=$((failed + 1))
	fi
	if ( cd "$REPO" && "$BIN/offscreen_bench" 60 ) >"$RAW/logs/example-offscreen_bench.log" 2>"$RAW/logs/example-offscreen_bench.err"; then
		if ! python3 "$ROOT/scripts/render_terminal_card.py" \
			--title 'offscreen_bench · headless frame timing' \
			--command './offscreen_bench 60' \
			--log "$RAW/logs/example-offscreen_bench.log" \
			--output "$OUT/examples/offscreen_bench.png" \
			--clean bench \
			--accent '#6fe0a8' >/dev/null; then
			echo "FAIL capture example: offscreen_bench card" >&2
			failed=$((failed + 1))
		fi
	else
		echo "FAIL capture example: offscreen_bench" >&2
		failed=$((failed + 1))
	fi
	return "$failed"
}

capture_tests() {
	local failed=0
	rm -f "$OUT"/tests/*.png
	local ppms="$RAW/tests/ppm"
	rm -rf "$ppms"
	mkdir -p "$ppms"
	echo "running full test suite with frame capture..."
	if NEOMYS_CAPTURE_DIR="$ppms" "$ROOT/scripts/test.sh" >"$RAW/logs/tests.log" 2>&1; then
		echo "test suite passed"
	else
		echo "FAIL test suite (see $RAW/logs/tests.log)" >&2
		failed=1
	fi
	for ppm in "$ppms"/visual/*.ppm; do
		[ -s "$ppm" ] || continue
		local name
		name="$(basename "$ppm" .ppm)"
		magick "$ppm" "$OUT/tests/visual-$name.png"
	done
	for ppm in "$ppms"/*.ppm; do
		[ -s "$ppm" ] || continue
		local name
		name="$(basename "$ppm" .ppm)"
		magick "$ppm" "$OUT/tests/$name.png"
	done
	return "$failed"
}

make_contact_sheet() {
	local dir="$1" output="$2"
	shopt -s nullglob
	local images=("$dir"/*.png)
	shopt -u nullglob
	[ "${#images[@]}" -gt 0 ] || return 0
	python3 "$ROOT/scripts/render_contact_sheet.py" "$dir" "$output"
}

write_manifest() {
	python3 "$ROOT/scripts/write_gallery_readme.py" "$OUT"
}

gallery_failed=0
if [ "$MODE" = all ] || [ "$MODE" = examples ]; then
	start_xvfb
	echo "== capturing examples =="
	example_sources | build_sources
	capture_examples || { echo "some example captures failed" >&2; gallery_failed=1; }
fi
if [ "$MODE" = all ] || [ "$MODE" = tests ]; then
	echo "== capturing tests =="
	capture_tests || { echo "some test captures failed" >&2; gallery_failed=1; }
fi

make_contact_sheet "$OUT/examples" "$OUT/contact-examples.png"
make_contact_sheet "$OUT/tests" "$OUT/contact-tests.png"
write_manifest
echo "gallery in $OUT"
exit "$gallery_failed"
