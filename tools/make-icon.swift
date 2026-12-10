// Draws the app icon and writes Resources/AppIcon.icns.
// Run it from the repo root: swift tools/make-icon.swift
import AppKit
import CoreGraphics
import Foundation

let size = 1024.0
let context = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func color(_ hex: UInt32, _ alpha: Double = 1) -> CGColor {
    CGColor(srgbRed: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255, alpha: alpha)
}

func linear(_ colors: [CGColor], from start: CGPoint, to end: CGPoint) {
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors as CFArray, locations: nil)!
    context.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

// The body follows the macOS icon grid: 824 points square with a margin of 100 on each side.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

// The drop shadow of the body.
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.35))
context.addPath(bodyPath)
context.setFillColor(color(0x18223A))
context.fillPath()
context.restoreGState()

// The glass of the scanner: a deep blue with a soft light from the top.
context.saveGState()
context.addPath(bodyPath)
context.clip()
linear([color(0x2A3A60), color(0x111a2e)], from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 100))

// One old photo lies on the glass at a small angle.
let scanLine = 470.0
func drawPhoto() {
    context.saveGState()
    context.translateBy(x: 512, y: 530)
    context.rotate(by: -7 * .pi / 180)
    let paper = CGRect(x: -270, y: -205, width: 540, height: 410)
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x000000, 0.45))
    context.setFillColor(color(0xF4EEE2))
    context.fill(paper)
    context.setShadow(offset: .zero, blur: 0, color: nil)
    let picture = paper.insetBy(dx: 30, dy: 30)
    context.saveGState()
    context.clip(to: picture)
    // A sepia sky, a low sun and two hills.
    linear([color(0xF1D7A6), color(0xC7905A)], from: CGPoint(x: 0, y: picture.maxY), to: CGPoint(x: 0, y: picture.minY))
    context.setFillColor(color(0xFFF1D0, 0.9))
    context.fillEllipse(in: CGRect(x: 55, y: 10, width: 110, height: 110))
    context.setFillColor(color(0x8A5A36))
    let back = CGMutablePath()
    back.move(to: CGPoint(x: picture.minX, y: -40))
    back.addCurve(to: CGPoint(x: picture.maxX, y: -10), control1: CGPoint(x: -100, y: 60), control2: CGPoint(x: 120, y: -90))
    back.addLine(to: CGPoint(x: picture.maxX, y: picture.minY))
    back.addLine(to: CGPoint(x: picture.minX, y: picture.minY))
    context.addPath(back)
    context.fillPath()
    context.setFillColor(color(0x5B3A24))
    let front = CGMutablePath()
    front.move(to: CGPoint(x: picture.minX, y: -110))
    front.addCurve(to: CGPoint(x: picture.maxX, y: -70), control1: CGPoint(x: -60, y: -30), control2: CGPoint(x: 80, y: -160))
    front.addLine(to: CGPoint(x: picture.maxX, y: picture.minY))
    front.addLine(to: CGPoint(x: picture.minX, y: picture.minY))
    context.addPath(front)
    context.fillPath()
    context.restoreGState()
    context.restoreGState()
}
drawPhoto()

// The part below the light is not scanned yet, so it lies in shadow.
context.setFillColor(color(0x0B1222, 0.55))
context.fill(CGRect(x: 0, y: 0, width: size, height: scanLine))

// The scan light: a bright line with a glow above it.
context.saveGState()
context.clip(to: CGRect(x: 0, y: scanLine, width: size, height: 90))
linear([color(0x7FE3FF, 0.0), color(0x7FE3FF, 0.28)], from: CGPoint(x: 0, y: scanLine + 90), to: CGPoint(x: 0, y: scanLine))
context.restoreGState()
context.setShadow(offset: .zero, blur: 22, color: color(0x7FE3FF, 0.9))
context.setFillColor(color(0xE8FBFF))
context.fill(CGRect(x: 0, y: scanLine - 5, width: size, height: 10))
context.restoreGState()

// A thin light edge around the body.
context.addPath(bodyPath)
context.setStrokeColor(color(0xFFFFFF, 0.12))
context.setLineWidth(3)
context.strokePath()

let image = context.makeImage()!
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let small = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        small.interpolationQuality = .high
        small.draw(image, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        let rep = NSBitmapImageRep(cgImage: small.makeImage()!)
        try rep.representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
    }
}
let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try process.run()
process.waitUntilExit()
let preview = NSBitmapImageRep(cgImage: image)
try preview.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: NSTemporaryDirectory() + "AppIcon-1024.png"))
print("Wrote Resources/AppIcon.icns")
