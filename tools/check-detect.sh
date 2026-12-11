#!/bin/zsh
# Runs the detection on every preview in testdata and compares the boxes with tools/detect-baseline.txt.
# Pass --update to write the current boxes as the new baseline after a change that you checked.
set -euo pipefail
cd "${0:A:h}/.."
out=build/tools/detect-now.txt
mkdir -p build/tools
tools/run.sh detect testdata/*.jpg > $out
if [[ "${1:-}" == "--update" ]]; then
  cp $out tools/detect-baseline.txt
  echo "Updated tools/detect-baseline.txt"
elif diff tools/detect-baseline.txt $out; then
  echo "Same boxes as the baseline"
fi
