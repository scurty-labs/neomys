#!/usr/bin/env bash
# Build and run one example, from anywhere:
#   scripts/run_example.sh              # triangle, until you close the window
#   scripts/run_example.sh triangle 120 # triangle, 120 frames
#   scripts/run_example.sh clear
#   scripts/run_example.sh enumerate    # headless
#
# Most examples live in themed groups under neomys/examples/; the nature scene and ship viewer
# stay in the sibling neomys-examples/. The name alone finds the source.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
EXAMPLES="$(cd "$ROOT/examples" && pwd -P)"
example_roots=("$EXAMPLES")
if [ -d "$ROOT/../neomys-examples" ]; then
	example_roots+=("$(cd "$ROOT/../neomys-examples" && pwd -P)")
fi
# Examples that locate bundled assets at runtime read ROOT first (model_viewer does), so pass it on.
export ROOT
name="${1:-triangle}"
shift || true

case "$name" in
	-h | --help)
		echo "usage: $0 NAME [frames]"
		echo "  builds and runs examples/<group>/NAME.v; nature-scene and ship live in neomys-examples/"
		echo "  examples: triangle, clear, lighting, ssao, shadow_cubes, diagnostics_hud, mandelbrot,"
		echo "            blackhole, nature-scene"
		exit 0
		;;
esac

if [ "$name" != "enumerate" ] && [ -z "${DISPLAY-}" ]; then
	echo "warning: DISPLAY is not set; a window can only appear in a desktop session." >&2
	echo "         run from a desktop terminal, or use: xvfb-run -a $0 $name" >&2
fi

bin="${TMPDIR:-/tmp}/neomys-example-$name"
if [ "$name" = "nature-scene" ]; then
	source="$(find "${example_roots[@]}" -type f -path '*/nature-scene/main.v' -print -quit)"
else
	source="$(find "${example_roots[@]}" -type f -name "$name.v" -print -quit)"
fi
if [ -z "$source" ]; then
	echo "error: no example source for '$name' under ${example_roots[*]}" >&2
	exit 2
fi
flags=()
# Windowed examples use the SDL3 window provider, so they need no -d x11 flag.
# Direct imports of the generated Vulkan bindings exceed V 0.5.2's default 10 GB compiler limit.
if grep -q '^import neomys\.vulkan$' "$source"; then
	flags+=(-no-memory-limit)
fi
v "${flags[@]}" -o "$bin" "$source"
echo "running $bin"
exec "$bin" "$@"
