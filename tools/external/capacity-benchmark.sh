#!/bin/bash
# SPDX-License-Identifier: MIT
# PERF-16. Only synthetic inputs, no native driver or system network access.
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ $# -gt 1 || ( $# == 1 && "$1" != --compare ) ]]; then
    echo "Usage: /bin/bash tools/external/capacity-benchmark.sh [--compare]" >&2
    exit 2
fi
base=c7cc133fefb50b83fa9c09c916ca5cbe95521cd9
T=$(mktemp -d)
echo "Local results: $T"
mkdir "$T/samples" "$T/test"
export TMPDIR="$T/test"
git archive "$base" Packages | tar -x -C "$T"
# No version-specific code in these two dependencies. Refuse drift instead
# of silently using a different policy engine or service wire on one side.
git diff --exit-code --quiet "$base" -- Packages/PolicyCore/Sources Packages/ExternalControl/Sources
if [[ ! -f Packages/ExternalFlow/.build/release/PolicyCore.o ]]; then
    /bin/bash dev.sh external-flow-test
fi
if [[ ! -f Packages/ExternalExecution/.build/release/ExternalControl.o ]]; then
    /bin/bash dev.sh external-execution-test
fi
R="$PWD/Packages/ExternalFlow/.build/release"
E="$PWD/Packages/ExternalExecution/.build/release"
flags=(-target arm64-apple-macos26.0 -O -whole-module-optimization -swift-version 6 -warnings-as-errors -parse-as-library -package-name externalflow)
for version in old new;do
    code=$PWD
    if [ "$version" = old ];then code=$T;fi
    out=$T/$version
    mkdir -p "$out"
    cp -R "$R"/PolicyCore.{swiftmodule,o} "$E"/ExternalControl.{swiftmodule,o} "$out/"
    for name in ExternalCore ExternalFlowWire ExternalFlowCore ExternalExecution; do
        project="$name"
        if [ "$name" = ExternalFlowCore ]; then project=ExternalFlow;fi
        src=$code/Packages/$project/Sources/$name
        files=("$src"/*.swift)
        if [ "$name" = ExternalExecution ]; then
          files=("$src"/{ExternalDomainResolution,ExternalLease,ExternalLeaseJournal}.swift)
        fi
        echo "$(date +%T) $version $name"
        swiftc "${flags[@]}" -enable-testing -I "$out" -emit-module -emit-object -module-name "$name" -emit-module-path "$out/$name.swiftmodule" "${files[@]}" -o "$out/$name.o"
    done
done

# Same-file assembly keeps the in-memory doubles private. Do not link
# NativeRouteDriver or the service entry point, even in the file-journal run.
fixture=Packages/ExternalExecution/Tests/ExternalExecutionTests/ExternalLeaseTests.swift
{
 sed '/^final class ExternalLeaseTests:/,$d; /^import XCTest/d' "$fixture"
 sed -n '/^private func cycle(/,/^}/p; /^private actor ShortPipe:/,/^}/p' tools/external/relay-benchmark.swift
 cat tools/external/capacity-benchmark.swift
} > "$T/Capacity.swift"
for version in old new;do
    code=$PWD
    define=CURRENT
    if [ "$version" = old ]; then code=$T; define=BASELINE; fi
    out=$T/$version
    swiftc -target arm64-apple-macos26.0 -O -whole-module-optimization -swift-version 6 -warnings-as-errors \
      -parse-as-library -package-name externalflow -I "$out" "$code"/Packages/ExternalFlow/Sources/ExternalFlowProvider/*.swift \
      "$T/Capacity.swift" "$out"/*.o -D "$define" -o "$out/bench"
done

for version in old new; do
    "$T/$version/bench" --limits
done
if [[ $# == 0 ]]; then exit 0; fi
# Two A/A noise samples, then five alternating ABBA/BAAB blocks per mode.
for mode in memory file; do
    option=""
    if [[ "$mode" == file ]]; then option=--file; fi
    i=0
    for version in old old old new new old new old old new old new new old new old old new old new new old; do
        file="$T/samples/$mode-$i-$version"
        /usr/bin/time -l "$T/$version/bench" $option > "$file.json" 2> "$file.time"
        echo "$mode $i $version $(head -1 "$file.time")"
        i=$((i+1))
    done
done
