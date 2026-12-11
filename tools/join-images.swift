import AppKit

/// Puts images side by side in one PNG, to compare the frames of an animation.
/// Usage: swift tools/join-images.swift <out.png> <image>...
let paths = Array(CommandLine.arguments.dropFirst(2))
let images = paths.compactMap { NSImage(contentsOfFile: $0) }
let width = images.map(\.size.width).reduce(0, +)
let height = images.map(\.size.height).max() ?? 0
let joined = NSImage(size: NSSize(width: width, height: height))
joined.lockFocus()
var x = 0.0
for image in images {
    image.draw(at: NSPoint(x: x, y: 0), from: .zero, operation: .copy, fraction: 1)
    x += image.size.width
}
joined.unlockFocus()
let bitmap = NSBitmapImageRep(data: joined.tiffRepresentation!)!
try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
