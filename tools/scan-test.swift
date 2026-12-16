import CoreGraphics
import Foundation
import ImageIO
import Network
import UniformTypeIdentifiers

/// Scans an area, prints the time of each block and looks for glitch lines in the raw scan. This talks to the scanner.
/// Usage: tools/run.sh scan-test <scanner address> <dpi> <x mm> <y mm> <width mm> <height mm> <out.jpg> [slow seconds]
/// The area is in mm from the top left corner of the bed. With slow seconds, the tool waits that long after
/// each block before it asks for the next block. Use it to make the scanner stop during the scan.
@main
enum ScanTest {
    static func main() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count >= 8, let dpi = Int(arguments[2]) else {
            print("Usage: scan-test <address> <dpi> <x mm> <y mm> <width mm> <height mm> <out.jpg> [slow seconds]")
            exit(2)
        }
        func units(_ text: String) -> Int { Int((Double(text) ?? 0) * Double(Bed.unitsPerInch) / 25.4) }
        let area = BedRect(x: units(arguments[3]), y: units(arguments[4]),
                           width: units(arguments[5]), height: units(arguments[6]))
        let slow = arguments.count > 8 ? Double(arguments[8]) ?? 0 : 0
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(arguments[1]), port: 9400)
        let start = Date()
        // The wait runs in the read loop, so the next block waits too.
        var wait: (@Sendable (CGImage) -> Void)? = nil
        if slow > 0 { wait = { _ in Thread.sleep(forTimeInterval: slow) } }
        let result = try await ScannerClient(endpoint: endpoint).scan(
            ScanRequest(dpi: dpi, mode: .color, area: area), progress: { _, _ in }, partial: wait)
        print(String(format: "scan %d x %d in %.1f s", result.image.width, result.image.height,
                     Date().timeIntervalSince(start)))
        for block in result.blocks {
            print(String(format: "block row %5d +%3d, %8d bytes, wait %5.2f s (%2d polls), read %5.2f s",
                         block.firstRow, block.lines, block.bytes, block.wait, block.polls, block.read))
        }
        let inside = CGRect(x: 0, y: 0, width: result.image.width, height: result.image.height)
            .insetBy(dx: Double(result.image.width) * 0.02, dy: Double(result.image.height) * 0.02)
        let seams = SeamCheck.find(in: result.image, regions: [inside])
        if seams.isEmpty { print("no lines") }
        for seam in seams {
            print(String(format: "LINE row %d, strength %.1f, score %.1f", seam.row, seam.strength, seam.score))
        }
        let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: arguments[7]) as CFURL,
                                                          UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, result.image,
                                   [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        CGImageDestinationFinalize(destination)
    }
}
