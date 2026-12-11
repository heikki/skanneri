import CoreGraphics
import Foundation
import ImageIO
import Network
import UniformTypeIdentifiers

/// Takes a 75 dpi preview of the whole bed and saves it as a JPEG. This talks to the scanner.
/// Usage: tools/run.sh preview <scanner address> <out.jpg>
@main
enum Preview {
    static func main() async throws {
        let arguments = CommandLine.arguments
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(arguments[1]), port: 9400)
        let result = try await ScannerClient(endpoint: endpoint).scan(ScanRequest(dpi: 75, mode: .color, area: .full)) { _, _ in }
        let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: arguments[2]) as CFURL,
                                                          UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, result.image,
                                   [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        CGImageDestinationFinalize(destination)
        print(result.image.width, result.image.height)
    }
}
