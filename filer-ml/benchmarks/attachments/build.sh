#!/bin/bash
set -eu
cd "$(dirname "$0")"
src=../../../Sources
out="${1:?Pass a new or existing scratch directory}"
mkdir -p "$out"
swiftc -O -module-cache-path "$out/modules" -parse-as-library -module-name FilelyCore -emit-module -emit-library -static -emit-module-path "$out/FilelyCore.swiftmodule" "$src"/FilelyCore/{Models,AttachmentFormatIntent,FileRanker,PreparedFileRanker}.swift -o "$out/libFilelyCore.a"
swiftc -O -module-cache-path "$out/modules" -I "$out" -L "$out" -lFilelyCore "$src/Filely/Integration/PretrainedSearch.swift" Replay.swift -o "$out/replay"
swiftc -O -module-cache-path "$out/modules" -parse-as-library -I "$out" -L "$out" -lFilelyCore ParityTest.swift -o "$out/check"
"$out/check"
