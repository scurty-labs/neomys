#!/usr/bin/env bash
# Verify the host-side dependencies that the harness and SDL provider rely on, and that the
# bundled modules are present. This intentionally checks the SDL V module revision because that
# binding is installed outside this repository.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
sdl_commit="${NEOMYS_SDL_COMMIT:-5849f59}"
sdl_version="${NEOMYS_SDL3_VERSION:-3.4.20}"
sdl_dir="${SDL_VMODULE_DIR:-$HOME/.vmodules/sdl}"

fail=0

if [ -f "$ROOT/mathx/mathx.v" ]; then
	echo "ok: mathx submodule (neomys/mathx)"
else
	echo "error: mathx submodule not found at $ROOT/mathx" >&2
	fail=1
fi

# The Vulkan bindings are bundled inside Neomys at neomys/vulkan. They need no separate install.
if [ -f "$ROOT/vulkan/vk.v" ] && [ -f "$ROOT/vulkan/helpers.v" ] &&
	[ -f "$ROOT/vulkan/vk.xml" ] && [ -f "$ROOT/vulkan/gen/gen.py" ] &&
	[ -f "$ROOT/vulkan/gen/coverage.py" ]; then
	echo "ok: bundled vulkan bindings (neomys/vulkan)"
else
	echo "error: bundled vulkan bindings are incomplete or missing at $ROOT/vulkan" >&2
	fail=1
fi

if [ ! -d "$sdl_dir/.git" ]; then
	echo "error: SDL V module not found at $sdl_dir" >&2
	echo "       install it with: v download https://github.com/vlang/sdl" >&2
	fail=1
else
	actual="$(git -C "$sdl_dir" rev-parse --short HEAD)"
	if [ "$actual" != "$sdl_commit" ]; then
		echo "error: SDL V module is $actual, expected $sdl_commit" >&2
		echo "       check out the pinned revision or set NEOMYS_SDL_COMMIT when intentionally testing another" >&2
		fail=1
	else
		echo "ok: SDL V module $actual"
	fi
fi

if command -v pkg-config >/dev/null 2>&1 && pkg-config --exists sdl3; then
	actual_sdl="$(pkg-config --modversion sdl3)"
	if [ "$actual_sdl" != "$sdl_version" ]; then
		echo "error: SDL3 is $actual_sdl, expected $sdl_version" >&2
		echo "       set NEOMYS_SDL3_VERSION when intentionally testing another release" >&2
		fail=1
	else
		echo "ok: SDL3 $actual_sdl"
	fi
else
	echo "error: SDL3 development files are required (pkg-config sdl3)" >&2
	fail=1
fi

if command -v glslangValidator >/dev/null 2>&1; then
	echo "ok: glslangValidator"
else
	echo "error: glslangValidator is required" >&2
	fail=1
fi

exit "$fail"
