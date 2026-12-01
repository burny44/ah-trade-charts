#!/usr/bin/env bash
# Builds AHTradeCharts-<version>.zip ready to upload to CurseForge.
set -euo pipefail
cd "$(dirname "$0")"
version=$(sed -n 's/^## Version: *//p' AHTradeCharts/AHTradeCharts.toc | tr -d '\r')
out="AHTradeCharts-$version.zip"
rm -f "$out"
python3 -I -c '
import sys, zipfile, pathlib
with zipfile.ZipFile(sys.argv[1], "w", zipfile.ZIP_DEFLATED) as z:
    for p in sorted(pathlib.Path("AHTradeCharts").rglob("*")):
        if p.is_file():
            z.write(p)
' "$out"
echo "Built $out"
