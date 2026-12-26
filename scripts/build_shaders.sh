#!/usr/bin/env bash
# Compile the engine GLSL shader sources and keep the committed SPIR-V in sync. Sources and
# desktop SPIR-V live in shaders/desktop/; mobile variants compile from the same sources into
# shaders/mobile/.
#
#   scripts/build_shaders.sh           rewrite any .spv that differs from its source
#   scripts/build_shaders.sh --check   fail if any committed .spv is missing or stale
#
# glslangValidator is a build-time tool only; the renderer embeds the resulting bytes.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$ROOT/shaders/desktop"
mkdir -p "$ROOT/shaders/mobile"
mobile_dir="$ROOT/shaders/mobile"

check=0
case "${1:-}" in
	--check)
		check=1
		;;
	-h | --help)
		echo "usage: scripts/build_shaders.sh [--check]"
		exit 0
		;;
	'') ;;
	*)
		echo "error: unknown option '$1' (try --help)" >&2
		exit 2
		;;
esac

if ! command -v glslangValidator >/dev/null 2>&1; then
	echo "error: glslangValidator is required (install glslang)" >&2
	exit 1
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
stale=0
shopt -s nullglob
includes=(-I"$PWD" -I"$ROOT/shaders")
sources=(*.vert *.frag *.comp)
if [ "${#sources[@]}" -eq 0 ]; then
	echo "error: no shader sources found" >&2
	exit 1
fi

for source in "${sources[@]}"; do
	output="${source}.spv"
	# The instanced PBR vertex shader is kept at SPIR-V 1.0: lavapipe's pipeline
	# compiler hangs on the 1.5 target for this entry point, while the older
	# target is valid on every device this renderer supports.
	target=(-V --target-env vulkan1.2)
	if [ "$source" = pbr_instanced.vert ]; then
		target=(-V --target-env vulkan1.0)
	fi
	if ! glslangValidator "${target[@]}" "${includes[@]}" -o "$tmp/$output" "$source" >"$tmp/compile.log" 2>&1; then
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

# The lean PBR variant compiles the same source with PBR_LEAN so common standard materials skip
# clearcoat, occlusion, UV transform and tiled-light work in the shader.
lean_output="pbr_lean.frag.spv"
lean_target=(-V --target-env vulkan1.2)
if ! glslangValidator "${lean_target[@]}" -DPBR_LEAN "${includes[@]}" -o "$tmp/$lean_output" pbr.frag >"$tmp/compile.log" 2>&1; then
	cat "$tmp/compile.log" >&2
	echo "error: failed to compile $lean_output" >&2
	exit 1
fi
if [ ! -f "$lean_output" ] || ! cmp -s "$tmp/$lean_output" "$lean_output"; then
	stale=1
	if [ "$check" = 1 ]; then
		echo "STALE $lean_output" >&2
	else
		cp "$tmp/$lean_output" "$lean_output"
		echo "updated $lean_output"
	fi
fi

# Devices limited to four bound descriptor sets omit the GI set from the PBR shaders. Compile the
# same source with PBR_NO_GI for the standard and lean variants.
for variant in "pbr_no_gi.frag.spv:pbr.frag:-DPBR_NO_GI" \
	"pbr_lean_no_gi.frag.spv:pbr.frag:-DPBR_NO_GI -DPBR_LEAN" \
	"pbr_mobile.frag.spv:pbr.frag:-DPBR_MOBILE" \
	"pbr_mobile_no_gi.frag.spv:pbr.frag:-DPBR_NO_GI -DPBR_MOBILE" \
	"pbr_mobile_opaque.frag.spv:pbr.frag:-DPBR_MOBILE -DPBR_MOBILE_OPAQUE" \
	"pbr_mobile_opaque_no_gi.frag.spv:pbr.frag:-DPBR_NO_GI -DPBR_MOBILE -DPBR_MOBILE_OPAQUE" \
	"glow_mobile.frag.spv:glow.frag:-DGLOW_MOBILE"; do
	output="${variant%%:*}"
	out_path="$PWD/$output"
	case "$output" in *_mobile*) out_path="$mobile_dir/$output" ;; esac
	rest="${variant#*:}"
	source="${rest%%:*}"
	flags="${rest#*:}"
	# shellcheck disable=SC2086
	if ! glslangValidator "${lean_target[@]}" $flags "${includes[@]}" -o "$tmp/$output" "$source" >"$tmp/compile.log" 2>&1; then
		cat "$tmp/compile.log" >&2
		echo "error: failed to compile $output" >&2
		exit 1
	fi
	if [ ! -f "$out_path" ] || ! cmp -s "$tmp/$output" "$out_path"; then
		stale=1
		if [ "$check" = 1 ]; then
			echo "STALE $output" >&2
		else
			cp "$tmp/$output" "$out_path"
			echo "updated $output"
		fi
	fi
done

if [ "$check" = 1 ] && [ "$stale" -ne 0 ]; then
	echo "error: committed SPIR-V is out of date; run scripts/build_shaders.sh" >&2
	exit 1
fi
