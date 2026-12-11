import CoreGraphics

/// Prints the windows of a process: the window number, the layer, on screen, the size and the name.
/// Use the number with `screencapture -o -x -l <number> out.png` to capture a window in the background.
/// Usage: swift tools/window-ids.swift <pid>
let pid = Int32(CommandLine.arguments[1])!
let windows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
for window in windows where (window[kCGWindowOwnerPID as String] as? Int32) == pid {
    let bounds = window[kCGWindowBounds as String] as? [String: Any] ?? [:]
    print(window[kCGWindowNumber as String] ?? "", window[kCGWindowLayer as String] ?? "",
          window[kCGWindowIsOnscreen as String] ?? false, bounds["Width"] ?? "", bounds["Height"] ?? "",
          window[kCGWindowName as String] ?? "")
}
