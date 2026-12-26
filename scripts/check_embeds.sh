#!/usr/bin/env bash
# Fail if a compile-time embedded file does not resolve relative to its source file.
#
#   scripts/check_embeds.sh
#
# V accepts a missing $embed_file path at compile time and only panics when the binary starts, so a
# moved example or test can build cleanly and fail in the harness. This walks the test and example
# source trees before the build and checks every target: the exact class of breakage a directory
# reorganisation causes.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
roots=("$ROOT/tests" "$ROOT/examples")
if [ -d "$ROOT/../neomys-examples" ]; then
	roots+=("$(cd "$ROOT/../neomys-examples" && pwd -P)")
fi
missing=0
total=0

while IFS= read -r -d '' source; do
	dir="$(dirname "$source")"
	while IFS= read -r target; do
		[ -n "$target" ] || continue
		total=$((total + 1))
		if [ ! -f "$dir/$target" ]; then
			echo "MISSING $source: $target" >&2
			missing=$((missing + 1))
		fi
	done < <(grep -oE "\\\$embed_file\\('[^']+'\\)" "$source" | sed "s/^.*('//; s/')$//")
done < <(find "${roots[@]}" -type f -name '*.v' -print0)

if [ "$missing" -ne 0 ]; then
	echo "error: $missing of $total embedded file path(s) do not resolve" >&2
	exit 1
fi
echo "ok: $total embedded file paths resolve"
