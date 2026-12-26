#!/usr/bin/env bash
# Builds libneomys_basis.a from Basis Universal's KTX2 transcoder and neomys_basis.cpp.
#
# The archive embeds the needed libstdc++/libgcc objects so V's TinyCC backend can link it without
# -lstdc++ (libgcc_eh's TLS unwinder is replaced by stubs in neomys_basis.cpp).
#
# Usage: ./third_party/basis/build_lib.sh [path-to-basis_universal]
#   path-to-basis_universal defaults to /tmp/basis_universal and must contain the
#   transcoder/ directory from https://github.com/BinomialLLC/basis_universal.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
basis_dir="${1:-/tmp/basis_universal}"
if [ -f "$basis_dir/basisu_transcoder.cpp" ]; then
	transcoder_dir="$basis_dir"
else
	transcoder_dir="$basis_dir/transcoder"
fi

if [ ! -f "$transcoder_dir/basisu_transcoder.cpp" ]; then
	echo "error: cannot find basisu_transcoder.cpp in $basis_dir or $basis_dir/transcoder" >&2
	echo "clone https://github.com/BinomialLLC/basis_universal and pass its path" >&2
	exit 1
fi

out_dir="$script_dir/lib"
obj_dir="$script_dir/lib/obj"
mkdir -p "$out_dir" "$obj_dir"

cxx="${CXX:-g++}"
defs=(-DBASISD_SUPPORT_KTX2=1 -DBASISD_SUPPORT_KTX2_ZSTD=0)
cxxflags=(-O2 -std=c++17 -fPIC -fno-exceptions -fno-rtti)

"$cxx" "${cxxflags[@]}" -I"$transcoder_dir" -I"$script_dir/include" "${defs[@]}" \
	-c "$transcoder_dir/basisu_transcoder.cpp" -o "$obj_dir/basisu_transcoder.o"
"$cxx" "${cxxflags[@]}" -I"$transcoder_dir" -I"$script_dir/include" "${defs[@]}" \
	-c "$script_dir/src/neomys_basis.cpp" -o "$obj_dir/neomys_basis.o"

libstdcxx="$("$cxx" -print-file-name=libstdc++.a)"
libgcc="$("$cxx" -print-file-name=libgcc.a)"
if [ ! -f "$libstdcxx" ] || [ ! -f "$libgcc" ]; then
	echo "error: static libstdc++.a and libgcc.a are required to build the archive" >&2
	exit 1
fi
"$cxx" -r -o "$obj_dir/neomys_basis_merged.o" "$obj_dir/neomys_basis.o" \
	"$obj_dir/basisu_transcoder.o" \
	-Wl,--start-group "$libstdcxx" "$libgcc" -Wl,--end-group
rm -f "$out_dir/libneomys_basis.a"
ar rcs "$out_dir/libneomys_basis.a" "$obj_dir/neomys_basis_merged.o"
rm -rf "$obj_dir"
echo "wrote $out_dir/libneomys_basis.a"
