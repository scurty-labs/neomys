#!/usr/bin/env bash
# Neomys test harness.
# Default: builds every test in parallel, runs headless tests in isolated parallel jobs with no
# DISPLAY, and runs window/Xlib tests one at a time on one shared Xvfb server, on software Vulkan
# (lavapipe) with validation layers on, so CI needs no GPU. One X server replaces the old per-test
# xvfb-run launch; the manifest keeps every test and example accounted for.
# --gpu: the same builds on the real Vulkan driver and the real X display, ending with a live resize of
# the migrated clear example. Needs DISPLAY, an installed GPU driver and xdotool.
set -euo pipefail

# Physical path: the bundled vulkan/ submodule is resolved relative to the module root, so invoking
# this script through a symlink must not leave a logical path behind.
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
EXAMPLES="$(cd "$ROOT/examples" && pwd -P)"
LEGACY_EXAMPLES=""
if [ -d "$ROOT/../neomys-examples" ]; then
	LEGACY_EXAMPLES="$(cd "$ROOT/../neomys-examples" && pwd -P)"
fi
example_roots=("$EXAMPLES")
if [ -n "$LEGACY_EXAMPLES" ]; then
	example_roots+=("$LEGACY_EXAMPLES")
fi
OUT="${TMPDIR:-/tmp}"

# V builds are the dominant fixed cost, and each one is independent. Cap the default so a large
# machine does not spawn more compilers than it can feed; override with NEOMYS_TEST_JOBS.
if [ -n "${NEOMYS_TEST_JOBS:-}" ]; then
	build_jobs="$NEOMYS_TEST_JOBS"
else
	build_jobs="$(nproc 2>/dev/null || echo 4)"
	if [ "$build_jobs" -gt 12 ]; then
		build_jobs=12
	fi
fi
case "$build_jobs" in
	'' | *[!0-9]* | 0)
		echo "error: NEOMYS_TEST_JOBS must be a positive integer" >&2
		exit 2
		;;
esac

gpu=0
quick=0
only=""
while [ "$#" -gt 0 ]; do
	arg="$1"
	shift
	case "$arg" in
		--gpu)
			gpu=1
			;;
		--quick)
			quick=1
			;;
		--only)
			if [ "$#" -lt 1 ]; then
				echo "error: --only needs a test or example name" >&2
				exit 2
			fi
			only="$1"
			shift
			;;
		-h | --help)
			echo "usage: scripts/test.sh [--gpu] [--quick] [--only NAME]"
			echo "  (no options)  lavapipe under Xvfb, no GPU needed"
			echo "  --gpu         real Vulkan driver and display, plus a live resize of clear"
			echo "  --quick       core headless tests only"
			echo "  --only NAME   one test or example from scripts/test-manifest.tsv"
			echo "                use test:NAME or example:NAME when the name exists in both"
			echo "  NEOMYS_TEST_JOBS=N  parallel build and headless jobs (default: min(nproc, 12))"
			exit 0
			;;
		*)
			echo "error: unknown option '$arg' (try --help)" >&2
			exit 2
			;;
	esac
done

export VK_INSTANCE_LAYERS="${VK_INSTANCE_LAYERS:-VK_LAYER_KHRONOS_validation}"
export VK_LOADER_DEBUG="${VK_LOADER_DEBUG:-error}"

# Never test a binary against stale embedded shaders, and never build one whose embedded files
# moved: V only fails those at startup.
echo "== shader sources =="
"$ROOT/scripts/build_shaders.sh" --check
"$ROOT/scripts/build_nature_shaders.sh" --check
"$ROOT/scripts/check_embeds.sh"

if [ "$gpu" = 1 ]; then
	if [ -z "${DISPLAY:-}" ]; then
		echo "error: --gpu needs a display: run it from a desktop terminal (DISPLAY is unset)" >&2
		exit 1
	fi
	if ! command -v xdotool >/dev/null 2>&1; then
		echo "error: --gpu needs xdotool for the live resize check" >&2
		exit 1
	fi
	if ! command -v vulkaninfo >/dev/null 2>&1; then
		echo "error: --gpu needs vulkaninfo to prove it is not on software Vulkan (install vulkan-tools)" >&2
		exit 1
	fi
	# The point of this mode is the real driver path, so a software device is a failure, not a note.
	device="$(vulkaninfo --summary 2>/dev/null | sed -n 's/.*deviceName *= *//p' | head -1 || true)"
	case "${device,,}" in
		'')
			echo "error: --gpu could not read a Vulkan device name from vulkaninfo" >&2
			exit 1
			;;
		*llvmpipe* | *lavapipe* | *softpipe* | *swiftshader* | *software*)
			echo "error: --gpu picked a software device: $device" >&2
			echo "unset VK_DRIVER_FILES, or point it at the real GPU ICD" >&2
			exit 1
			;;
	esac
	echo "== device: $device =="
	# No ICD override: the loader picks the real GPU driver. VK_DRIVER_FILES still wins if it is set.
	env_label="GPU"
else
	export VK_DRIVER_FILES="${VK_DRIVER_FILES:-/usr/share/vulkan/icd.d/lvp_icd.json}"
	if [ ! -f "$VK_DRIVER_FILES" ]; then
		echo "error: no lavapipe ICD at $VK_DRIVER_FILES" >&2
		echo "install it: pacman -S vulkan-swrast" >&2
		exit 1
	fi
	if ! command -v Xvfb >/dev/null 2>&1; then
		echo "error: Xvfb is required for the software-display suite" >&2
		exit 1
	fi
	env_label="Xvfb"
fi

# One X server for the whole suite. xvfb-run starts a fresh server (and an xauth cookie) per test,
# which costs about three seconds even when the test itself takes thirty milliseconds.
xvfb_pid=""
cleanup_xvfb() {
	if [ -n "$xvfb_pid" ]; then
		kill "$xvfb_pid" 2>/dev/null || true
		wait "$xvfb_pid" 2>/dev/null || true
		xvfb_pid=""
	fi
}
trap cleanup_xvfb EXIT

start_xvfb() {
	local n
	for n in $(seq 99 199); do
		if [ -e "/tmp/.X${n}-lock" ] || [ -S "/tmp/.X11-unix/X${n}" ]; then
			continue
		fi
		Xvfb ":$n" -screen 0 1280x720x24 -nolisten tcp >"$OUT/neomys_xvfb.log" 2>&1 &
		xvfb_pid=$!
		for _ in {1..100}; do
			if [ -S "/tmp/.X11-unix/X${n}" ]; then
				export DISPLAY=":$n"
				return 0
			fi
			if ! kill -0 "$xvfb_pid" 2>/dev/null; then
				break
			fi
			sleep 0.02
		done
		cleanup_xvfb
	done
	echo "error: could not start Xvfb on displays :99..:199" >&2
	return 1
}

# Tests live in grouped directories under tests/; the harness lists them by name and this lookup
# finds whichever group holds one, so a new group needs no second list to stay in sync.
build_test() {
	local source flags=()
	source="$(find "$ROOT/tests" -type f -name "$1.v" -print -quit)"
	if [ -z "$source" ]; then
		echo "FAIL build test: $1 (no source under tests/)" >&2
		return 1
	fi
	# X11 is opt-in, so tests that call neomys.create_window need -d x11.
	if grep -q 'neomys\.create_window(' "$source"; then
		flags+=(-d x11)
	fi
	# Direct imports of the generated Vulkan bindings exceed V 0.5.2's default 10 GB compiler limit.
	if grep -q '^import neomys\.vulkan$' "$source"; then
		flags+=(-no-memory-limit)
	fi
	v "${flags[@]}" -o "$OUT/neomys_$1" "$source" || {
		echo "FAIL build test: $1" >&2
		return 1
	}
}

# Examples are grouped by theme under examples/; the nature scene and ship viewer live in the
# sibling neomys-examples/. Like build_test, the lookup follows the file wherever it lives.
build_example() {
	local name="$1" source flags=()
	local roots=("$EXAMPLES")
	if [ -n "${LEGACY_EXAMPLES:-}" ]; then
		roots+=("$LEGACY_EXAMPLES")
	fi
	source="$(find "${roots[@]}" -type f -name "$name.v" -print -quit)"
	if [ -z "$source" ]; then
		echo "FAIL build example: $name (no source under examples/ or neomys-examples/)" >&2
		return 1
	fi
	# Every windowed example uses SDL3, so the example build needs no -d x11 flag.
	# Direct imports of the generated Vulkan bindings exceed V 0.5.2's default 10 GB compiler limit.
	if grep -q '^import neomys\.vulkan$' "$source"; then
		flags+=(-no-memory-limit)
	fi
	v "${flags[@]}" -o "$OUT/neomys_module_$name" "$source" || {
		echo "FAIL build example: $name" >&2
		return 1
	}
}

export ROOT EXAMPLES LEGACY_EXAMPLES OUT
export -f build_test build_example

MANIFEST="$ROOT/scripts/test-manifest.tsv"

manifest_names() {
	awk -F '\t' -v kind="$1" -v lane="$2" '
		$0 !~ /^#/ && $1 == kind && $2 == lane { print $3 }
	' "$MANIFEST"
}

# Every test and example file must be present in the manifest. Active entries must point at a
# source; exclude entries keep an omitted program visible instead of silently losing coverage.
verify_manifest() {
	if [ ! -f "$MANIFEST" ]; then
		echo "error: missing manifest: $MANIFEST" >&2
		return 1
	fi
	declare -A seen_test=() seen_example=()
	local kind lane name note source
	while IFS=$'\t' read -r kind lane name note; do
		[ -n "$kind" ] || continue
		case "$kind" in
			\#*) continue ;;
			test)
				case "$lane" in
					headless | display | exclude) ;;
					*)
						echo "error: manifest test $name has unknown lane '$lane'" >&2
						return 1
						;;
				esac
				if [ -n "${seen_test[$name]:-}" ]; then
					echo "error: duplicate test in manifest: $name" >&2
					return 1
				fi
				seen_test[$name]=1
				source="$(find "$ROOT/tests" -type f -name "$name.v" -print -quit)"
				;;
			example)
				case "$lane" in
					run | exclude) ;;
					*)
						echo "error: manifest example $name has unknown lane '$lane'" >&2
						return 1
						;;
				esac
				if [ -n "${seen_example[$name]:-}" ]; then
					echo "error: duplicate example in manifest: $name" >&2
					return 1
				fi
				seen_example[$name]=1
				source="$(find "${example_roots[@]}" -type f -name "$name.v" -print -quit)"
				;;
			*)
				echo "error: manifest has unknown kind '$kind'" >&2
				return 1
				;;
		esac
		if [ -z "$source" ]; then
			# The two showcase rows live in the optional sibling neomys-examples/ tree.
			if [ "$kind" = example ] && [ "$lane" = exclude ] && [ -z "$LEGACY_EXAMPLES" ]; then
				continue
			fi
			echo "error: manifest $kind '$name' has no source file" >&2
			return 1
		fi
	done <"$MANIFEST"

	local path stem
	while IFS= read -r path; do
		stem="$(basename "$path" .v)"
		if [ -z "${seen_test[$stem]:-}" ]; then
			echo "error: test file is not in the manifest: ${path#$ROOT/}" >&2
			return 1
		fi
	done < <(find "$ROOT/tests" -type f -name '*.v' | sort)
	while IFS= read -r path; do
		stem="$(basename "$path" .v)"
		if [ -z "${seen_example[$stem]:-}" ]; then
			echo "error: example file is not in the manifest: ${path#$ROOT/}" >&2
			return 1
		fi
	done < <(find "${example_roots[@]}" -type f -name '*.v' | sort)
}

build_many() {
	local fn="$1"
	shift
	echo "== build $# item(s) with $build_jobs job(s) =="
	[ "$#" -eq 0 ] && return 0
	printf '%s\n' "$@" | xargs -P "$build_jobs" -n 1 bash -c "$fn \"\$0\""
}

# Any stderr output is a failure: with validation enabled, a clean run is silent. Some drivers and
# layer builds report validation VUIDs on stdout instead, so stdout is scanned for those too - tests
# are free to print progress lines.
run_clean() {
	local label="$1"
	shift
	local err out status=0
	err="$(mktemp "$OUT/neomys-stderr.XXXXXX")"
	out="$(mktemp "$OUT/neomys-stdout.XXXXXX")"
	timeout "${NEOMYS_TEST_TIMEOUT:-240}" "$@" >"$out" 2>"$err" || status=$?
	if [ -s "$out" ]; then
		cat "$out"
	fi
	if [ "$status" -ne 0 ]; then
		echo "FAIL $label (exit $status)" >&2
		cat "$err" >&2
		rm -f "$err" "$out"
		return 1
	fi
	if [ -s "$err" ]; then
		echo "FAIL $label: unexpected stderr (validation or loader messages)" >&2
		cat "$err" >&2
		rm -f "$err" "$out"
		return 1
	fi
	if grep -Eq 'Validation Error|VUID-' "$out"; then
		echo "FAIL $label: validation errors on stdout" >&2
		rm -f "$err" "$out"
		return 1
	fi
	rm -f "$err" "$out"
}

verify_manifest || exit 1

# Tests that own a window or Xlib surface run one at a time after the headless lane. The manifest
# is the source of truth, and verify_manifest rejects a new untouched or duplicate file.
headless_tests=()
display_tests=()
examples=()
# Fixed core set for fast local feedback; the full lanes below come from the manifest.
if [ "$quick" = 1 ]; then
	headless_tests=(smoke errors render_graph metrics gpu_pass_timing)
elif [ -n "$only" ]; then
	only_kind=""
	only_name="$only"
	case "$only" in
		test:*) only_kind=test; only_name=${only#test:} ;;
		example:*) only_kind=example; only_name=${only#example:} ;;
	esac
	if [ "$only_kind" = test ]; then
		if manifest_names test headless | grep -Fxq "$only_name"; then
			headless_tests=("$only_name")
		elif manifest_names test display | grep -Fxq "$only_name"; then
			display_tests=("$only_name")
		else
			echo "error: '$only_name' is not an active manifest test" >&2
			exit 2
		fi
	elif [ "$only_kind" = example ]; then
		if manifest_names example run | grep -Fxq "$only_name"; then
			examples=("$only_name")
		else
			echo "error: '$only_name' is not an active manifest example" >&2
			exit 2
		fi
	else
		is_test=0
		is_example=0
		if manifest_names test headless | grep -Fxq "$only_name"; then is_test=1; fi
		if manifest_names test display | grep -Fxq "$only_name"; then is_test=1; fi
		if manifest_names example run | grep -Fxq "$only_name"; then is_example=1; fi
		if [ "$is_test" = 1 ] && [ "$is_example" = 1 ]; then
			echo "error: '$only_name' is both a test and an example; use test:$only_name or example:$only_name" >&2
			exit 2
		elif [ "$is_test" = 1 ]; then
			if manifest_names test headless | grep -Fxq "$only_name"; then
				headless_tests=("$only_name")
			else
				display_tests=("$only_name")
			fi
		elif [ "$is_example" = 1 ]; then
			examples=("$only_name")
		else
			echo "error: '$only_name' is not an active manifest test or example" >&2
			exit 2
		fi
	fi
else
	mapfile -t headless_tests < <(manifest_names test headless)
	mapfile -t display_tests < <(manifest_names test display)
	mapfile -t examples < <(manifest_names example run)
fi
if [ -z "$LEGACY_EXAMPLES" ]; then
	filtered_tests=()
	for name in "${headless_tests[@]}"; do
		case "$name" in
			nature_assets | ship_gltf)
				echo "== skip $name: neomys-examples assets not present ==" >&2
				;;
			*)
				filtered_tests+=("$name")
				;;
		esac
	done
	headless_tests=("${filtered_tests[@]}")
	filtered_examples=()
	for name in "${examples[@]}"; do
		if [ "$name" = tree_shadows ]; then
			echo "== skip $name: neomys-examples assets not present ==" >&2
		else
			filtered_examples+=("$name")
		fi
	done
	examples=("${filtered_examples[@]}")
fi
tests=("${headless_tests[@]}" "${display_tests[@]}")
display_set=" ${display_tests[*]} "

run_test() {
	local name="$1"
	if [ -n "${NEOMYS_CAPTURE_DIR:-}" ]; then
		mkdir -p "$NEOMYS_CAPTURE_DIR"
		export NEOMYS_CAPTURE_PPM="$NEOMYS_CAPTURE_DIR/$name.ppm"
		rm -f "$NEOMYS_CAPTURE_PPM"
		if [ "$name" = visual ]; then
			export NEOMYS_VISUAL_OUTPUT="$NEOMYS_CAPTURE_DIR/visual"
		else
			unset NEOMYS_VISUAL_OUTPUT
		fi
	else
		unset NEOMYS_CAPTURE_PPM
		unset NEOMYS_VISUAL_OUTPUT
	fi
	if [ "$gpu" = 1 ]; then
		echo "== run $name: $env_label =="
		run_clean "$name ($env_label)" "$OUT/neomys_$name"
		return
	fi
	case "$display_set" in
		*" $name "*)
			echo "== run $name: $env_label =="
			run_clean "$name ($env_label)" "$OUT/neomys_$name"
			;;
		*)
			echo "== run $name: headless =="
			run_clean "$name (headless)" env -u DISPLAY "$OUT/neomys_$name"
			;;
	esac
}

if [ "$gpu" = 0 ] && { [ "${#display_tests[@]}" -gt 0 ] || [ "${#examples[@]}" -gt 0 ]; }; then
	start_xvfb || exit 1
fi

if [ "${#tests[@]}" -gt 0 ]; then
	build_many build_test "${tests[@]}"
fi

run_headless_parallel() {
	local jobs="$build_jobs"
	local name log status_dir
	local -a pids=()
	status_dir="$OUT/neomys_status"
	rm -rf "$status_dir"
	mkdir -p "$status_dir"
	echo "== run ${#headless_tests[@]} headless test(s) with $jobs job(s) =="
	for name in "${headless_tests[@]}"; do
		while [ "${#pids[@]}" -ge "$jobs" ]; do
			wait "${pids[0]}" || true
			pids=("${pids[@]:1}")
		done
		(
			log="$OUT/neomys_${name}.log"
			if run_test "$name" >"$log" 2>&1; then
				echo 0 >"$status_dir/$name"
			else
				echo $? >"$status_dir/$name"
			fi
		) &
		pids+=("$!")
	done
	for pid in "${pids[@]}"; do
		wait "$pid" || true
	done
	local failed=0
	for name in "${headless_tests[@]}"; do
		if [ "$(cat "$status_dir/$name")" = 0 ]; then
			echo "== ok $name (headless)"
		else
			failed=$((failed + 1))
			echo "FAIL $name (headless)" >&2
			cat "$OUT/neomys_${name}.log" >&2
		fi
	done
	if [ "$failed" -ne 0 ]; then
		return 1
	fi
}

if [ "$gpu" = 1 ]; then
	for t in "${tests[@]}"; do
		run_test "$t"
	done
else
	if [ "${#headless_tests[@]}" -gt 0 ]; then
		run_headless_parallel || exit 1
	fi
	for t in "${display_tests[@]}"; do
		run_test "$t"
	done
fi

# Windowed examples, one frame budget each. Pure benchmarks (instancing_bench, perf_audit,
# offscreen_bench), examples already covered by a focused window/headless test (msaa_scene,
# lighting, ssao), and the full nature scene (deferred until the PBR phases are complete) are not
# part of the default correctness suite; scripts/run_example.sh still runs them.
if [ "${#examples[@]}" -gt 0 ]; then
	build_many build_example "${examples[@]}"
	for example in "${examples[@]}"; do
		run_clean "renderer module $example ($env_label)" \
			"$OUT/neomys_module_$example" 5
	done
fi

# The raytraced example has no scene graph to inspect, so assert the shader actually covered the
# centre of the frame with lit pixels. A black or missing output now fails instead of passing as a
# five-frame smoke test.
if [[ " ${examples[*]} " == *" blackhole "* ]]; then
	echo "== blackhole pixel check =="
	export NEOMYS_BLACKHOLE_CHECK=1
	run_clean "blackhole pixel check ($env_label)" "$OUT/neomys_module_blackhole" 2
	unset NEOMYS_BLACKHOLE_CHECK
fi

# clear keeps a fixed swapchain and exits on resize, so resizing its window proves the demo notices
# the change instead of presenting a stale swapchain.
if [ "$gpu" = 1 ] && [[ " ${examples[*]} " == *" clear "* ]]; then
	echo "== clear: live resize =="
	out="$OUT/neomys_resize.out"
	err="$OUT/neomys_resize.err"
	: >"$out"
	: >"$err"
	"$OUT/neomys_module_clear" 100000 >"$out" 2>"$err" &
	clear_pid=$!
	# Poll instead of `xdotool search --sync`: a demo that dies before mapping its window should fail
	# now, not after a fixed timeout.
	wid=""
	for _ in {1..40}; do
		# `xdotool search` exits 1 and prints nothing until the window exists; `|| true` keeps
		# `set -e`/`pipefail` from killing the script on the first miss.
		wid="$(xdotool search --name '^neomys clear$' 2>/dev/null | head -1 || true)"
		if [ -n "$wid" ]; then
			break
		fi
		if ! kill -0 "$clear_pid" 2>/dev/null; then
			echo "FAIL clear live resize: clear exited before its window appeared" >&2
			cat "$err" >&2
			exit 1
		fi
		sleep 0.05
	done
	if [ -z "$wid" ]; then
		echo "FAIL clear live resize: the window never appeared" >&2
		kill "$clear_pid" 2>/dev/null || true
		exit 1
	fi
	sleep 2
	xdotool windowsize "$wid" 800 480 || true
	for _ in {1..25}; do
		kill -0 "$clear_pid" 2>/dev/null || break
		sleep 0.2
	done
	if kill -0 "$clear_pid" 2>/dev/null; then
		echo "FAIL clear live resize: still running 5s after the resize" >&2
		kill "$clear_pid" 2>/dev/null || true
		exit 1
	fi
	status=0
	wait "$clear_pid" || status=$?
	if [ "$status" -ne 0 ] || [ -s "$err" ]; then
		echo "FAIL clear live resize (exit $status)" >&2
		cat "$err" >&2
		exit 1
	fi
	if ! grep -q 'window resized' "$out"; then
		echo "FAIL clear live resize: the demo never saw the resize" >&2
		cat "$out" >&2
		exit 1
	fi
	echo "== clear live resize: ok =="
fi

echo "== parity report =="
# The Vulkan bindings are bundled inside Neomys at neomys/vulkan.
vulkan_dir="${NEOMYS_VULKAN_DIR:-$ROOT/vulkan}"
if [ ! -f "$vulkan_dir/gen/coverage.py" ]; then
	echo "error: bundled vulkan bindings not found at $vulkan_dir (set NEOMYS_VULKAN_DIR to override)" >&2
	exit 1
fi
python3 "$vulkan_dir/gen/coverage.py"
