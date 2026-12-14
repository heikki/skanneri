#!/bin/zsh
# Builds one tool with the detection sources and runs it.
# Usage: tools/run.sh <tool> [arguments]. The tool is tools/<tool>.swift. The binary goes to build/tools.
set -euo pipefail
cd "${0:A:h}/.."
tool=$1
shift
mkdir -p build/tools
sources=(Sources/AutoCrop.swift Sources/EdgeFit.swift Sources/ScannerClient.swift)
if [[ $tool == draw-boxes ]]; then
  # The drawing also shows the boxes that Vision found before the filters.
  # This copy of AutoCrop returns those boxes when AutoCrop.rawMode is true.
  sed -e 's/    private static func area(/    static func area(/' \
      -e 's/        return keepOuter(boxes, seam: seam).flatMap {/        return AutoCrop.rawMode ? boxes : keepOuter(boxes, seam: seam).flatMap {/' \
      Sources/AutoCrop.swift > build/tools/AutoCropRaw.swift
  grep -q "AutoCrop.rawMode ? boxes" build/tools/AutoCropRaw.swift || { echo "AutoCrop changed: update tools/run.sh" >&2; exit 1; }
  printf '\nextension AutoCrop {\n    nonisolated(unsafe) static var rawMode = false\n}\n' >> build/tools/AutoCropRaw.swift
  sources=(build/tools/AutoCropRaw.swift Sources/EdgeFit.swift Sources/ScannerClient.swift)
fi
if [[ $tool == handoff-test ]]; then
  # The handoff test needs the handoff and the files of the photos.
  sources+=(Sources/PhotoHandoff.swift Sources/PhotoLibrary.swift Sources/Output.swift)
fi
if [[ $tool == page-scan-test ]]; then
  # The page scan test needs the simulated scanner, the cuts, the corrections and the handoff.
  sources+=(Sources/SimulatedScanner.swift Sources/PageScan.swift Sources/QuarterTurns.swift Sources/FadeRestore.swift
            Sources/PhotoHandoff.swift Sources/PhotoLibrary.swift Sources/Output.swift)
fi
if [[ $tool == box-editor-test ]]; then
  # The box editor test needs the editor and the turns of the view.
  sources+=(Sources/BoxEditor.swift Sources/QuarterTurns.swift)
fi
if [[ $tool == preview-correction-test ]]; then
  # The preview correction test needs the corrections and the cuts.
  sources+=(Sources/PreviewCorrection.swift Sources/FadeRestore.swift Sources/Output.swift)
fi
if [[ $tool == find-at || $tool == draw-truth ]]; then
  # The click score reads the true boxes with the code of the score tool.
  sed 's/^@main$//' tools/score.swift > build/tools/ScoreLib.swift
  sources+=(build/tools/ScoreLib.swift)
fi
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos14 $sources tools/$tool.swift -o build/tools/$tool
build/tools/$tool "$@"
