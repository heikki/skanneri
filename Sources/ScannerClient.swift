import CoreGraphics
import Foundation
import ImageIO
import Network

/// The bed of the SL-C48x in 1/1200 inch.
enum Bed {
    static let width = 10208
    static let height = 14040
    static let unitsPerInch = 1200
}

enum ColorMode: String, CaseIterable, Identifiable {
    case color
    case gray

    var id: String { rawValue }

    var code: UInt8 {
        switch self {
        case .color: 0x05
        case .gray: 0x03
        }
    }

    var label: String {
        switch self {
        case .color: "Väri"
        case .gray: "Harmaa"
        }
    }
}

/// A scan area on the bed, in 1/1200 inch from the top left corner.
struct BedRect: Equatable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int

    static let full = BedRect(x: 0, y: 0, width: Bed.width, height: Bed.height)

    /// The scanner paints a white frame of about 2 mm along each edge of a window.
    /// This margin keeps that frame outside the area that the app keeps.
    static let edgeMargin = 180

    /// The area grown by the margin on each side, and kept on the bed.
    func expanded(by margin: Int) -> BedRect {
        let left = max(0, x - margin)
        let top = max(0, y - margin)
        let right = min(Bed.width, x + width + margin)
        let bottom = min(Bed.height, y + height + margin)
        return BedRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    func union(_ other: BedRect) -> BedRect {
        let left = min(x, other.x)
        let top = min(y, other.y)
        let right = max(x + width, other.x + other.width)
        let bottom = max(y + height, other.y + other.height)
        return BedRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}

struct ScanRequest {
    var dpi: Int
    var mode: ColorMode
    var area: BedRect
}

/// The image of one scan and the bed area that the image shows.
struct ScanResult {
    var image: CGImage
    var area: BedRect
    var dpi: Int
    /// The time of each block that the scanner sent. The simulated scanner gives none.
    var blocks: [BlockTime] = []

    /// The pixels of the image for one bed unit.
    var scale: Double { Double(dpi) / Double(Bed.unitsPerInch) }

    /// A point of the bed in the pixels of the image, from the top left of the image.
    func pixel(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - Double(area.x)) * scale, y: (point.y - Double(area.y)) * scale)
    }

    /// The bed row of a row of the image.
    func bedY(ofRow row: Int) -> Double {
        Double(area.y) + Double(row) / scale
    }
}

/// The time of one block of a scan.
struct BlockTime {
    /// The first row of the block in the image.
    var firstRow: Int
    var lines: Int
    var bytes: Int
    /// The seconds from the end of the previous block, or from the start, until the scanner had this block ready.
    var wait: Double
    /// The number of status requests that found no block ready.
    var polls: Int
    /// The seconds to read the block.
    var read: Double
}

enum ScannerError: LocalizedError {
    case closed
    case timeout
    case busy(command: String, status: UInt8)
    case badReply(String)
    case badImage

    var errorDescription: String? {
        switch self {
        case .closed: "Skanneri sulki yhteyden."
        case .timeout: "Skanneri ei vastannut ajoissa."
        case .busy(let command, let status): "Skanneri on varattu (\(command), tila \(String(status, radix: 16)))."
        case .badReply(let what): "Odottamaton vastaus: \(what)."
        case .badImage: "Kuvadataa ei voinut lukea."
        }
    }
}

/// One TCP connection to the scanner. It reads exact byte counts.
/// The connection lives for one call of `run`. It closes when the body ends, throws or is cancelled.
struct Connection: Sendable {
    private let connection: NetworkConnection<TCP>

    /// Opens a connection, runs the body on it and closes it.
    /// The connection starts at the first send of the body. It must be ready within `openTimeout`.
    /// When the scanner refuses the connection or cannot be reached, the error comes at once and the body stops.
    static func run<T: Sendable>(to endpoint: NWEndpoint, openTimeout: TimeInterval = 8,
                                 _ body: @escaping @Sendable (Connection) async throws -> T) async throws -> T {
        var result: T?
        try await withNetworkConnection(to: endpoint, using: { TCP() }) { connection in
            let ready = AsyncThrowingStream<Void, Error> { continuation in
                connection.onStateUpdate { _, state in
                    switch state {
                    case .ready: continuation.finish()
                    case .waiting(let error), .failed(let error): continuation.finish(throwing: error)
                    case .cancelled: continuation.finish(throwing: ScannerError.closed)
                    default: break
                    }
                }
            }
            result = try await withThrowingTaskGroup(of: T?.self) { group in
                // The first task waits until the connection is ready. An error of the connection stops the body.
                group.addTask {
                    try await withTimeout(openTimeout) { for try await _ in ready {} }
                    return nil
                }
                group.addTask { try await body(Connection(connection: connection)) }
                defer { group.cancelAll() }
                while let next = try await group.next() {
                    if let next { return next }
                }
                throw ScannerError.closed
            }
        }
        // A cancel ends the connection without an error. Then there is no result.
        guard let result else {
            try Task.checkCancellation()
            throw ScannerError.closed
        }
        return result
    }

    func send(_ bytes: [UInt8], timeout: TimeInterval = 30) async throws {
        try await withTimeout(timeout) { [connection] in
            try await connection.send(Data(bytes))
        }
    }

    /// Reads the byte count. The time limit applies to each part that comes, so a long block can take more time.
    func receive(_ count: Int, timeout: TimeInterval = 30) async throws -> Data {
        var buffer = Data()
        while buffer.count < count {
            let remaining = count - buffer.count
            let chunk = try await withTimeout(timeout) { [connection] in
                try await connection.receive(atMost: remaining).content
            }
            // An empty part means that the scanner closed the connection.
            guard !chunk.isEmpty else { throw ScannerError.closed }
            buffer.append(chunk)
        }
        return buffer
    }
}

/// Runs the operation and throws `ScannerError.timeout` if it takes too long.
/// The group waits for the operation also after the timeout, so the operation must stop at a cancel.
/// The steps of the connection stop at a cancel. Other operations can use `onTimeout` to stop.
func withTimeout<T: Sendable>(_ seconds: TimeInterval, onTimeout: @escaping @Sendable () -> Void = {},
                              _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            onTimeout()
            throw ScannerError.timeout
        }
        defer { group.cancelAll() }
        return try await group.next()!
    }
}

/// A scanner that the app uses for the preview and the scan.
/// The app uses `ScannerClient` over the network. The test copy of the app and the tools use `SimulatedScanner`,
/// which reads a saved preview.
protocol Scanner {
    /// The name of the model, for the test of the connection.
    func modelName() async throws -> String
    /// Scans the request. `progress` gets the lines read and the lines expected.
    /// `partial`, if given, gets the image so far after each block, at its full height. The part not read yet is clear.
    /// The result can cover a larger area than the request. Its area tells the true area.
    func scan(_ request: ScanRequest, progress: @escaping @Sendable (Int, Int) -> Void,
              partial: (@Sendable (CGImage) -> Void)?) async throws -> ScanResult
}

extension Scanner {
    /// Scans the request without the image so far.
    func scan(_ request: ScanRequest, progress: @escaping @Sendable (Int, Int) -> Void) async throws -> ScanResult {
        try await scan(request, progress: progress, partial: nil)
    }
}

/// The SL-C48x on the network. It talks the Samsung MFP scan protocol of docs/protocol.md.
struct ScannerClient: Scanner {
    var endpoint: NWEndpoint

    static let resolutionCodes: [Int: UInt8] = [75: 0, 100: 10, 150: 2, 200: 9, 300: 5, 600: 7, 1200: 8]
    static let resolutions = resolutionCodes.keys.sorted()

    func modelName() async throws -> String {
        try await Connection.run(to: endpoint) { connection in
            try await connection.send([0x1b, 0xa8, 0x12, 0x00])
            let reply = try await connection.receive(0x46)
            let name = String(decoding: reply[4..<36], as: UTF8.self)
            return name.trimmingCharacters(in: .whitespaces.union(.controlCharacters))
        }
    }

    /// Scans one window. The window holds the area of the request and can be a little larger.
    func scan(_ request: ScanRequest, progress: @escaping @Sendable (Int, Int) -> Void,
              partial: (@Sendable (CGImage) -> Void)?) async throws -> ScanResult {
        let window = Self.window(for: request.area)
        let expectedLines = window.area.height * request.dpi / Bed.unitsPerInch

        return try await Connection.run(to: endpoint) { [self] connection in
            // Just after a scan the scanner can answer with a non-zero status for a while. Ask again.
            var reserve = try await command(connection, 0x16)
            let reserveStart = Date()
            while reserve[1] != 0 {
                guard Date().timeIntervalSince(reserveStart) < 30 else {
                    throw ScannerError.busy(command: "reserve", status: reserve[1])
                }
                try await Task.sleep(for: .milliseconds(500))
                reserve = try await command(connection, 0x16)
            }

            do {
                // The scanner can also answer "busy" (status 2) to the window for a while after a scan. Ask again.
                var reply = Data()
                let windowStart = Date()
                repeat {
                    if !reply.isEmpty { try await Task.sleep(for: .milliseconds(500)) }
                    try await connection.send(Self.setWindow(request, window: window))
                    reply = try await connection.receive(0x20)
                } while reply[0] == 0xa8 && reply[1] == 2 && Date().timeIntervalSince(windowStart) < 30
                guard reply[0] == 0xa8, reply[1] == 0 else { throw ScannerError.badReply("set window \(hex(reply))") }

                let start = try await command(connection, 0x31)
                guard start[1] == 0 else { throw ScannerError.busy(command: "start", status: start[1]) }

                var strips: [CGImage] = []
                var blocks: [BlockTime] = []
                var lines = 0
                var idleSince = Date()
                var polls = 0
                while true {
                    try Task.checkCancellation()
                    let status = try await command(connection, 0x28)
                    guard status[1] == 0, status[3] & 0x80 != 0 else {
                        if Date().timeIntervalSince(idleSince) > 120 { throw ScannerError.timeout }
                        polls += 1
                        try await Task.sleep(for: .milliseconds(100))
                        continue
                    }
                    let ready = Date()
                    let wait = ready.timeIntervalSince(idleSince)
                    let length = Int(status[4]) << 24 | Int(status[5]) << 16 | Int(status[6]) << 8 | Int(status[7])
                    let blockLines = Int(status[8]) << 8 | Int(status[9])
                    let pixels = Int(status[10]) << 8 | Int(status[11])
                    try await connection.send([0x1b, 0xa8, 0x29, 0x00])
                    let data = try await connection.receive(length)
                    blocks.append(BlockTime(firstRow: lines, lines: blockLines, bytes: length, wait: wait, polls: polls,
                                            read: Date().timeIntervalSince(ready)))
                    polls = 0
                    strips.append(try Self.decodeBlock(data, pixels: pixels, lines: blockLines, mode: request.mode))
                    lines += blockLines
                    progress(lines, expectedLines)
                    if let partial, let image = Self.partialImage(strips, height: max(expectedLines, lines)) {
                        partial(image)
                    }
                    if status[3] & 0x01 != 0 { break }
                    idleSince = Date()
                }
                try await finish(connection)
                guard let image = Self.stack(strips, mode: request.mode) else { throw ScannerError.badImage }
                return ScanResult(image: image, area: window.area, dpi: request.dpi, blocks: blocks)
            } catch {
                try? await finish(connection)
                throw error
            }
        }
    }

    private func finish(_ connection: Connection) async throws {
        _ = try await command(connection, 0x06)
        _ = try await command(connection, 0x17)
    }

    private func command(_ connection: Connection, _ code: UInt8) async throws -> Data {
        try await connection.send([0x1b, 0xa8, code, 0x00])
        let reply = try await connection.receive(0x20)
        guard reply[0] == 0xa8 else { throw ScannerError.badReply(hex(reply)) }
        return reply
    }

    /// The offset uses a step of 1/100 inch. The window grows to keep the asked area inside it.
    static func window(for area: BedRect) -> (area: BedRect, offset: (x: Int, y: Int)) {
        let step = Bed.unitsPerInch / 100
        let x = max(0, area.x) / step
        let y = max(0, area.y) / step
        let left = x * step
        let top = y * step
        var width = min(area.x + area.width, Bed.width) - left
        var height = min(area.y + area.height, Bed.height) - top
        width = max(64, (width + 7) / 8 * 8)
        height = max(64, height)
        width = min(width, Bed.width - left)
        height = min(height, Bed.height - top)
        return (BedRect(x: left, y: top, width: width, height: height), (x, y))
    }

    static func setWindow(_ request: ScanRequest, window: (area: BedRect, offset: (x: Int, y: Int))) -> [UInt8] {
        let resolution = resolutionCodes[request.dpi] ?? 5
        func be32(_ value: Int) -> [UInt8] {
            [UInt8(value >> 24 & 0xff), UInt8(value >> 16 & 0xff), UInt8(value >> 8 & 0xff), UInt8(value & 0xff)]
        }
        func inches(_ hundredths: Int) -> [UInt8] {
            [UInt8(hundredths / 100), UInt8(hundredths % 100)]
        }
        return [0x1b, 0xa8, 0x24, 0x13, 0x30]
            + be32(window.area.width) + be32(window.area.height)
            + [resolution, resolution]
            + inches(window.offset.x) + inches(window.offset.y)
            + [request.mode.code, 0x06, 0x02, 0x02, 0x40, 0x00]
    }

    /// A block is a JPEG strip. If it does not start with a JPEG marker, the block holds raw rows.
    static func decodeBlock(_ data: Data, pixels: Int, lines: Int, mode: ColorMode) throws -> CGImage {
        if data.starts(with: [0xff, 0xd8]) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw ScannerError.badImage }
            return image
        }
        let channels = mode == .color ? 3 : 1
        guard pixels > 0, lines > 0, data.count >= pixels * lines * channels,
              let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(
                  width: pixels, height: lines, bitsPerComponent: 8, bitsPerPixel: 8 * channels,
                  bytesPerRow: pixels * channels,
                  space: channels == 3 ? CGColorSpaceCreateDeviceRGB() : CGColorSpaceCreateDeviceGray(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw ScannerError.badImage }
        return image
    }

    /// The strips so far at the top of a clear image of the given height.
    static func partialImage(_ strips: [CGImage], height: Int) -> CGImage? {
        guard let first = strips.first,
              let context = CGContext(data: nil, width: first.width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        var top = height
        for strip in strips {
            top -= strip.height
            context.draw(strip, in: CGRect(x: 0, y: top, width: strip.width, height: strip.height))
        }
        return context.makeImage()
    }

    static func stack(_ strips: [CGImage], mode: ColorMode) -> CGImage? {
        guard let first = strips.first else { return nil }
        let width = first.width
        let height = strips.reduce(0) { $0 + $1.height }
        let gray = mode == .gray
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: gray ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        var top = height
        for strip in strips {
            top -= strip.height
            context.draw(strip, in: CGRect(x: 0, y: top, width: strip.width, height: strip.height))
        }
        return context.makeImage()
    }
}

func hex(_ data: Data) -> String {
    data.prefix(16).map { String(format: "%02x", $0) }.joined(separator: " ")
}
