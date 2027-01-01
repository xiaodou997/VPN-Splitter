#!/bin/bash
# SPDX-License-Identifier: MIT
# In-memory only. Compile the same core and provider write methods as the product.
set -euo pipefail
cd "$(dirname "$0")/../.."
base=23d1e38111d8eeb6ee83359357d92a196e6f4ba3
r=Packages/ExternalFlow/.build/release
if [[ ! -f "$r/ExternalCore.o" ]]; then /bin/bash dev.sh external-flow-test; fi
t=$(mktemp -d)
echo "$t"
src=Packages/ExternalFlow/Sources
git archive "$base" "$src" | tar -x -C "$t"
flags=(-O -swift-version 6 -target arm64-apple-macos26.0 -parse-as-library -package-name externalflow -whole-module-optimization -warnings-as-errors)
for variant in before after; do
    folder=$src
    if [[ $variant == before ]]; then folder="$t/$src"; fi
    out="$t/$variant"
    mkdir "$out"
    swiftc "${flags[@]}" -I "$r" -module-name ExternalFlowCore -emit-object -emit-module \
        -emit-module-path "$out/ExternalFlowCore.swiftmodule" "$folder"/ExternalFlowCore/*.swift -o "$out/ExternalFlowCore.o"
    python3 - "$folder" "$out" <<'PY'
from pathlib import Path
import sys
src, out = map(Path, sys.argv[1:])
text = (src / "ExternalFlowProvider/ExternalFlowRelayEngine.swift").read_text()
methods = text.split("private final class UDPFlowSource:", 1)[1].split("    func close()", 1)[0]
methods = methods[methods.index("    func writeDatagrams("):]
endpoint = text[text.index("extension ExternalFlowUDPEndpoint {"):text.index("/// Builds one UDP NWConnection")]
bench = Path("tools/external/udp-download-benchmark.swift").read_text()
(out / "main.swift").write_text(bench.replace("// PROVIDER_WRITE", methods) + "\n" + endpoint)
PY
    swiftc "${flags[@]}" -I "$out" -I "$r" "$out/main.swift" "$out/ExternalFlowCore.o" \
        "$r"/{ExternalFlowWire,PolicyCore,ExternalCore}.o -o "$out/run"
done
for variant in before after after before after before before after; do
    "$t/$variant/run" | sed "s/^/$variant /" | tee -a "$t/times"
done
python3 - "$t/times" <<'PY'
from collections import defaultdict
from statistics import median
import sys
pairs = defaultdict(list)
for line in open(sys.argv[1]):
    version, case, p50, p95 = line.split()
    pairs[case, version].append((float(p50), float(p95)))
for case in sorted({k for k, _ in pairs}):
    for i in range(2):
        a,b = [median(x[i] for x in pairs[case,v]) for v in ("before","after")]
        print(f"{case} {('P50','P95')[i]} us {a:.2f} -> {b:.2f} {100*(b/a-1):+.1f}%")
PY
