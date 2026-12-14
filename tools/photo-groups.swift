// Groups scanned photos that probably come from the same shooting session.
// Usage: swift photo-groups.swift <out folder> <photo folder>...
// The tool reads each JPEG, finds a Vision feature print, the print size and the colour cast.
// It joins the photos with average linkage and writes groups.txt and one contact sheet for each group.
// THRESHOLD=<value> sets the largest distance in a group. The default is 0.55. A value of 1.1 works on scanned albums.
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Vision

struct Photo {
    let path: String
    let name: String
    let thumb: CGImage
    let print: VNFeaturePrintObservation
    let widthMM: Double
    let heightMM: Double
    let chroma: Double
    let tone: (Double, Double, Double)
}

func thumbnail(_ url: URL, size: Int) -> (CGImage, Int, Int, Double)? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
    let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
    let h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
    let dpi = props[kCGImagePropertyDPIWidth] as? Double ?? 1200
    let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                 kCGImageSourceThumbnailMaxPixelSize: size,
                                 kCGImageSourceCreateThumbnailWithTransform: true]
    guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
    return (img, w, h, dpi > 0 ? dpi : 1200)
}

// Finds the mean colour and the mean colour strength of a small copy.
func colour(_ img: CGImage) -> (Double, (Double, Double, Double)) {
    let n = 32
    var px = [UInt8](repeating: 0, count: n * n * 4)
    let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.interpolationQuality = .medium
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: n, height: n))
    var r = 0.0, g = 0.0, b = 0.0, c = 0.0
    for i in 0..<(n * n) {
        let pr = Double(px[i * 4]), pg = Double(px[i * 4 + 1]), pb = Double(px[i * 4 + 2])
        r += pr; g += pg; b += pb
        c += max(pr, pg, pb) - min(pr, pg, pb)
    }
    let k = Double(n * n)
    return (c / k / 255, (r / k / 255, g / k / 255, b / k / 255))
}

func load(_ path: String) -> Photo? {
    let url = URL(fileURLWithPath: path)
    guard let (img, w, h, dpi) = thumbnail(url, size: 512) else { return nil }
    let req = VNGenerateImageFeaturePrintRequest()
    req.imageCropAndScaleOption = .scaleFit
    try? VNImageRequestHandler(cgImage: img).perform([req])
    guard let fp = req.results?.first else { return nil }
    let (c, t) = colour(img)
    let mm = 25.4 / dpi
    let a = Double(w) * mm, b = Double(h) * mm
    return Photo(path: path, name: url.lastPathComponent, thumb: img, print: fp,
                 widthMM: max(a, b), heightMM: min(a, b), chroma: c, tone: t)
}

func distance(_ a: Photo, _ b: Photo) -> Double {
    var d: Float = 0
    try? a.print.computeDistance(&d, to: b.print)
    // A different print size often means a different film or a different order of prints.
    let size = (abs(a.widthMM - b.widthMM) + abs(a.heightMM - b.heightMM)) / 20
    // A colour photo and a black and white photo seldom come from the same session.
    let bw = abs(min(a.chroma, 0.15) - min(b.chroma, 0.15)) * 3
    let cast = (abs(a.tone.0 - b.tone.0) + abs(a.tone.1 - b.tone.1) + abs(a.tone.2 - b.tone.2))
    return Double(d) + min(size, 0.4) + bw + cast * 0.5
}

func sheet(_ photos: [Photo], title: String, to path: String, cell: Int = 300, columns: Int = 6) {
    let cols = min(columns, photos.count), rows = (photos.count + cols - 1) / cols
    let w = cols * cell, h = rows * (cell + 24) + 40
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(gray: 0.15, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.current = ns
    let big: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 22), .foregroundColor: NSColor.white]
    let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.lightGray]
    NSAttributedString(string: title, attributes: big).draw(at: CGPoint(x: 10, y: h - 32))
    for (i, p) in photos.enumerated() {
        let col = i % cols, row = i / cols
        let x = col * cell, y = h - 40 - (row + 1) * (cell + 24)
        let s = Double(cell - 12) / Double(max(p.thumb.width, p.thumb.height))
        let tw = Double(p.thumb.width) * s, th = Double(p.thumb.height) * s
        ctx.draw(p.thumb, in: CGRect(x: Double(x) + (Double(cell) - tw) / 2, y: Double(y) + 24 + (Double(cell) - th) / 2, width: tw, height: th))
        NSAttributedString(string: p.name, attributes: small).draw(at: CGPoint(x: x + 8, y: y + 4))
    }
    NSGraphicsContext.current = nil
    let img = ctx.makeImage()!
    let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    CGImageDestinationFinalize(dest)
}

@main struct Main {
    static func main() {
        let args = CommandLine.arguments
        guard args.count >= 3 else { print("Usage: photo-groups <out> <folder>..."); exit(1) }
        let out = args[1]
        try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        let threshold = Double(ProcessInfo.processInfo.environment["THRESHOLD"] ?? "") ?? 0.55
        var files: [String] = []
        for folder in args[2...] {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            files += names.filter { $0.lowercased().hasSuffix(".jpg") || $0.lowercased().hasSuffix(".jpeg") }
                .sorted().map { folder + "/" + $0 }
        }
        let start = Date()
        var photos = [Photo?](repeating: nil, count: files.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: files.count) { i in
            let p = load(files[i])
            lock.lock(); photos[i] = p; lock.unlock()
        }
        // A photo in two albums comes once.
        var seen = Set<String>()
        let ps = photos.compactMap { $0 }.filter { seen.insert($0.name).inserted }
        print("read \(ps.count) photos in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
        if ProcessInfo.processInfo.environment["OVERVIEW"] != nil {
            // Write all photos in name order, 48 on each sheet.
            let sorted = ps.sorted { $0.path < $1.path }
            for (k, i) in stride(from: 0, to: sorted.count, by: 48).enumerated() {
                let part = Array(sorted[i..<min(i + 48, sorted.count)])
                sheet(part, title: "Photos \(i + 1)–\(i + part.count)", to: String(format: "%@/overview-%02d.jpg", out, k + 1), cell: 220, columns: 8)
            }
            return
        }
        let n = ps.count
        var d = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
        for i in 0..<n { for j in (i + 1)..<max(n, i + 1) { d[i][j] = distance(ps[i], ps[j]); d[j][i] = d[i][j] } }
        // Write the nearest photos of each photo, for a check of the distances.
        var near = ""
        for i in 0..<n {
            let order = (0..<n).filter { $0 != i }.sorted { d[i][$0] < d[i][$1] }.prefix(4)
            near += ps[i].name + "  " + order.map { ps[$0].name.prefix(15) + String(format: " %.2f", d[i][$0]) }.joined(separator: "  ") + "\n"
        }
        try? near.write(toFile: "\(out)/neighbours.txt", atomically: true, encoding: .utf8)
        // Join the two nearest groups until the nearest pair is too far apart. Use average linkage.
        var groups: [[Int]] = (0..<n).map { [$0] }
        while true {
            var best = Double.infinity, bi = -1, bj = -1
            for i in 0..<groups.count {
                for j in (i + 1)..<groups.count {
                    var s = 0.0
                    for a in groups[i] { for b in groups[j] { s += d[a][b] } }
                    let avg = s / Double(groups[i].count * groups[j].count)
                    if avg < best { best = avg; bi = i; bj = j }
                }
            }
            if bi < 0 || best > threshold { break }
            groups[bi] += groups[bj]
            groups.remove(at: bj)
        }
        groups.sort { $0.count > $1.count }
        var text = ""
        var singles: [Int] = []
        var k = 0
        for g in groups {
            if g.count == 1 { singles += g; continue }
            k += 1
            let members = g.sorted { ps[$0].name < ps[$1].name }
            text += "Group \(k) (\(g.count)): " + members.map { ps[$0].name }.joined(separator: " ") + "\n"
            sheet(members.map { ps[$0] }, title: "Group \(k), \(g.count) photos", to: String(format: "%@/group-%02d.jpg", out, k))
        }
        if !singles.isEmpty {
            text += "Single (\(singles.count)): " + singles.map { ps[$0].name }.sorted().joined(separator: " ") + "\n"
            sheet(singles.map { ps[$0] }, title: "Photos without a group, \(singles.count)", to: "\(out)/singles.jpg")
        }
        try? text.write(toFile: "\(out)/groups.txt", atomically: true, encoding: .utf8)
        print(text)
    }
}
