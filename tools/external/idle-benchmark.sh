#!/bin/bash
# SPDX-License-Identifier: MIT
# Offline before/after comparison. See docs/evidence/ex-perf-15.md.
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ ! -f Packages/ExternalFlow/.build/release/ExternalCore.o ]]; then
    /bin/bash dev.sh external-flow-test
fi
export PYTHONDONTWRITEBYTECODE=1
T=$(mktemp -d)
export T
echo "$T"
C=Packages/ExternalFlow/Sources/ExternalFlowCore
R=Packages/ExternalFlow/.build/release
git archive efe76e582e4a28befbbc0b22f23cf0d83beef5a9 "$C" Packages/ExternalExecution/Sources/RouteService | tar -x -C "$T"
python3 - <<'PY'
from pathlib import Path
import os, sys
sys.path.insert(0, 'tests/external_execution')
from test_route_listener import listener_fixture, SERVICE
t = Path(os.environ['T'])
for variant, base in [('before', t), ('after', Path.cwd())]:
    service = (base / SERVICE).read_text()
    bench = Path('tools/external/idle-benchmark.swift').read_text()
    if variant == 'before':
        main = service[service.index('@main struct RouteServiceMain'):]
        task = main[main.index('        let watchdog = Task {'):main.index('        signal(SIGTERM')]
        bench = bench.replace('        // BASE_WATCHDOG', task + '        defer { watchdog.cancel() }')
    (t / (variant + '.swift')).write_text(listener_fixture(service) + '\n' + bench)
PY
flags=(-O -swift-version 6 -target arm64-apple-macos26.0 -parse-as-library -warnings-as-errors)
for variant in before after; do
    src="$C"
    if [ "$variant" = before ]; then src="$T/$C"; fi
    out="$T/$variant"
    mkdir "$out"
    swiftc "${flags[@]}" -D SERVICE "$out.swift" -o "$out/service"
    swiftc "${flags[@]}" -whole-module-optimization -package-name externalflow -I "$R" \
        -module-name ExternalFlowCore -emit-object -emit-module -emit-module-path "$out/ExternalFlowCore.swiftmodule" \
        "$src"/*.swift -o "$out/ExternalFlowCore.o"
    for scenario in flow udp; do
        define=MIXED
        if [ "$scenario" = udp ]; then define=UDP_ONLY; fi
        swiftc "${flags[@]}" -D "$define" -I "$out" -I "$R" tools/external/idle-benchmark.swift \
            "$out/ExternalFlowCore.o" "$R"/{ExternalFlowWire,PolicyCore,ExternalCore}.o -o "$out/$scenario"
    done
done
function paired_idle_run() {
    local mode=$1 duration=$2 first=$3 second=$4 label=$5
    "$T/$first/$mode" "$duration" > "$T/$mode-$label-$first.txt" & left=$!
    "$T/$second/$mode" "$duration" > "$T/$mode-$label-$second.txt" & right=$!
    wait "$left"
    wait "$right"
}
paired_idle_run service 300 before after long & s=$!
paired_idle_run flow 300 before after long & f=$!
paired_idle_run udp 90 before after long & u=$!
wait "$u"
wait "$s"
wait "$f"
round=0
for first in before after after before after before before after; do
    round=$((round+1))
    second=before
    if [ "$first" = before ]; then second=after; fi
    paired_idle_run service 12 "$first" "$second" "$round" & s=$!
    paired_idle_run flow 12 "$first" "$second" "$round" & f=$!
    wait "$s"
    wait "$f"
done
