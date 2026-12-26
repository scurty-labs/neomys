#!/usr/bin/env bash
# Compile the nature scene's shaders and keep the embedded SPIR-V in sync. The sources stay in
# neomys-examples/nature-scene/shaders next to the example; only the script lives in scripts/. The wind bend
# is shared with the engine's sway shadow shader (shaders/wind_bend.glsl), so -I points there.
# When the sibling showcase tree is absent (for example in a standalone module copy), the script
# reports a skip and exits 0.
#
#   scripts/build_nature_shaders.sh           rewrite any .spv that differs from its source
#   scripts/build_nature_shaders.sh --check   fail if any committed .spv is missing or stale
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"

check=0
case "${1:-}" in
	--check)
		check=1
		;;
	-h | --help)
		echo "usage: scripts/build_nature_shaders.sh [--check]"
		exit 0
		;;
	'') ;;
	*)
		echo "error: unknown option '$1' (try --help)" >&2
		exit 2
		;;
esac

nature_shaders="$ROOT/../neomys-examples/nature-scene/shaders"
if [ ! -d "$nature_shaders" ]; then
	echo "skip: nature-scene shaders not present at $nature_shaders"
	exit 0
fi
cd "$nature_shaders"

if ! command -v glslangValidator >/dev/null 2>&1; then
	echo "error: glslangValidator is required (install glslang)" >&2
	exit 1
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
engine_shaders="$ROOT/shaders"
stale=0
shopt -s nullglob
sources=(*.vert *.frag *.comp)
if [ "${#sources[@]}" -eq 0 ]; then
	echo "error: no shader sources found" >&2
	exit 1
fi

for source in "${sources[@]}"; do
	output="${source}.spv"
	if ! glslangValidator -V --target-env vulkan1.2 -I"$engine_shaders" -o "$tmp/$output" "$source" >"$tmp/compile.log" 2>&1; then
		cat "$tmp/compile.log" >&2
		echo "error: failed to compile $source" >&2
		exit 1
	fi
	if [ -f "$output" ] && cmp -s "$tmp/$output" "$output"; then
		continue
	fi
	stale=1
	if [ "$check" = 1 ]; then
		echo "STALE $output" >&2
	else
		cp "$tmp/$output" "$output"
		echo "updated $output"
	fi
done

if [ "$check" = 1 ] && [ "$stale" -ne 0 ]; then
	echo "error: committed project SPIR-V is out of date; run scripts/build_nature_shaders.sh" >&2
	exit 1
fi