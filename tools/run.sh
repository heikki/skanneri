#!/bin/zsh
# Builds one tool with the detection sources and runs it.
# Usage: tools/run.sh <tool> [arguments]. The tool is tools/<tool>.swift. The binary goes to build/tools.
set -euo pipefail
cd "${0:A:h}/.."
source tools/lib/swiftc.sh
tool=$1
shift
mkdir -p build/tools
sources=(Sources/CropBox.swift Sources/AutoCrop.swift Sources/EdgeFit.swift Sources/ScannerClient.swift)
if [[ $tool == handoff-test ]]; then
  # The handoff test needs the handoff and the files of the photos.
  sources+=(Sources/PhotoHandoff.swift Sources/PhotoLibrary.swift Sources/Output.swift)
fi
if [[ $tool == page-scan-test ]]; then
  # The page scan test needs the simulated scanner, the cuts, the corrections and the handoff.
  sources+=(Sources/SimulatedScanner.swift Sources/PageScan.swift Sources/QuarterTurns.swift Sources/FadeRestore.swift
            Sources/PhotoHandoff.swift Sources/PhotoLibrary.swift Sources/Output.swift Sources/SeamCheck.swift)
fi
if [[ $tool == page-test ]]; then
  # The page test needs the page, the box editor, the turns of the view and the corrections.
  sources+=(Sources/Page.swift Sources/BoxEditor.swift Sources/QuarterTurns.swift Sources/FadeRestore.swift)
fi
if [[ $tool == box-editor-test ]]; then
  # The box editor test needs the editor and the turns of the view.
  sources+=(Sources/BoxEditor.swift Sources/QuarterTurns.swift)
fi
if [[ $tool == preview-correction-test ]]; then
  # The preview correction test needs the corrections and the cuts.
  sources+=(Sources/PreviewCorrection.swift Sources/FadeRestore.swift Sources/Output.swift)
fi
if [[ $tool == seam-check || $tool == seam-check-test || $tool == scan-test ]]; then
  # The check for glitch lines.
  sources+=(Sources/SeamCheck.swift)
fi
if [[ $tool == score || $tool == find-at || $tool == draw-truth ]]; then
  # These tools read the checked boxes in tools/detect-truth.txt.
  sources+=(tools/lib/Truth.swift)
fi
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos26 $sources tools/$tool.swift -o build/tools/$tool
build/tools/$tool "$@"
