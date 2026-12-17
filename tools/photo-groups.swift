// Groups scanned photos that probably come from the same shooting session.
// Usage: swift photo-groups.swift <out folder> <photo folder>...
// The tool reads each JPEG, finds a Vision feature print, the print size and the colour cast.
// It joins the photos with average linkage and writes groups.txt and one contact sheet for each group.
// THRESHOLD=<value> sets the largest distance in a group. The default is 0.55. A value of 0.9 works on scanned albums.
// The print size and the corner type must agree. PHYSICAL=<value> sets their weight.
// LINKAGE=complete uses the largest distance between groups. DPI=<value> sets the scan resolution when a file says 72 dpi.
// OVERVIEW=1 also writes all photos on sheets in name order.
// For speed, build it with: swiftc -O -parse-as-library tools/photo-groups.swift -o build/tools/photo-groups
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
    let borderMM: Double
    let cornerMM: Double
}

// Finds the white border of the print and the white corners outside a round corner, in mm.
// The border is the median width of the 4 sides. The corner is the median white length on the 4 diagonals.
func paper(_ img: CGImage, mmPerPixel: Double) -> (Double, Double) {
    let w = img.width, h = img.height
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    func white(_ x: Int, _ y: Int) -> Bool {
        let i = (y * w + x) * 4
        let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
        return min(r, g, b) >= 190 && max(r, g, b) - min(r, g, b) < 45
    }
    func side(_ count: Int, _ across: Int, _ point: (Int, Int) -> (Int, Int)) -> Int {
        for k in 0..<(count / 6) {
            var n = 0, all = 0
            for t in stride(from: across / 5, to: across * 4 / 5, by: 2) {
                let (x, y) = point(k, t); all += 1
                if white(x, y) { n += 1 }
            }
            if Double(n) < Double(all) * 0.6 { return k }
        }
        return count / 6
    }
    let sides = [side(h, w) { k, t in (t, k) }, side(h, w) { k, t in (t, h - 1 - k) },
                 side(w, h) { k, t in (k, t) }, side(w, h) { k, t in (w - 1 - k, t) }].sorted()
    var corners: [Int] = []
    for (sx, sy) in [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)] {
        var k = 0
        while k < min(w, h) / 4 && white(sx == 0 ? k : sx - k, sy == 0 ? k : sy - k) { k += 1 }
        corners.append(k)
    }
    corners.sort()
    let border = Double(sides[1] + sides[2]) / 2 * mmPerPixel
    let corner = Double(corners[1] + corners[2]) / 2 * mmPerPixel * 2.squareRoot()
    return (border, corner)
}

func thumbnail(_ url: URL, size: Int) -> (CGImage, Int, Int, Double)? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
    let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
    let h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
    // An export from Photos says 72 dpi. Use the scan resolution then. DPI=<value> sets it. The default is 1200.
    var dpi = props[kCGImagePropertyDPIWidth] as? Double ?? 0
    if dpi < 300 { dpi = Double(ProcessInfo.processInfo.environment["DPI"] ?? "") ?? 1200 }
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
    let (border, corner) = paper(img, mmPerPixel: max(a, b) / Double(max(img.width, img.height)))
    return Photo(path: path, name: url.lastPathComponent, thumb: img, print: fp,
                 widthMM: max(a, b), heightMM: min(a, b), chroma: c, tone: t, borderMM: border, cornerMM: corner)
}

// Finds the corner type of a print: 1 for round corners, 0 for square corners, nil when the corner is not clear.
func cornerType(_ p: Photo) -> Int? {
    if p.cornerMM < 1.0 { return 0 }
    if p.cornerMM > 1.5 && p.cornerMM < 3.5 { return 1 }
    return nil
}

// PHYSICAL=<value> multiplies the weight of the print size and the corners. The default is 1.
let physical = Double(ProcessInfo.processInfo.environment["PHYSICAL"] ?? "") ?? 1

func distance(_ a: Photo, _ b: Photo) -> Double {
    var d: Float = 0
    try? a.print.computeDistance(&d, to: b.print)
    // Prints from one film come from one lab order. They have the same size to a part of a mm.
    let m = max(abs(a.widthMM - b.widthMM), abs(a.heightMM - b.heightMM))
    var paper = max(0, m - 0.6) * 0.5
    if m > 3 { paper += 1.5 }
    // The lab cut the corners of one order in the same way.
    if let ca = cornerType(a), let cb = cornerType(b), ca != cb { paper += 0.5 }
    // A colour photo and a black and white photo seldom come from the same session.
    let bw = abs(min(a.chroma, 0.15) - min(b.chroma, 0.15)) * 3
    let cast = (abs(a.tone.0 - b.tone.0) + abs(a.tone.1 - b.tone.1) + abs(a.tone.2 - b.tone.2))
    return Double(d) + paper * physical + bw + cast * 0.5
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

// Draws several groups on one sheet, one group in each row.
func rows(_ groups: [(Int, [Photo])], to path: String) {
    let cell = 150, label = 50, per = 10, text = 16
    let lines = groups.map { ($0.1.count + per - 1) / per }.reduce(0, +)
    let w = label + per * cell, h = lines * (cell + text) + groups.count * 8
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(gray: 0.15, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    let font: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 20), .foregroundColor: NSColor.white]
    let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.lightGray]
    var y = h
    for (k, g) in groups {
        y -= 8
        NSAttributedString(string: "\(k)", attributes: font).draw(at: CGPoint(x: 6, y: y - 30))
        for (i, p) in g.enumerated() {
            if i > 0 && i % per == 0 { y -= cell + text }
            let s = Double(cell - 6) / Double(max(p.thumb.width, p.thumb.height))
            let tw = Double(p.thumb.width) * s, th = Double(p.thumb.height) * s
            let x = label + (i % per) * cell
            ctx.draw(p.thumb, in: CGRect(x: Double(x), y: Double(y - cell) + 3, width: tw, height: th))
            // Show the date and the number of the scan, for example 13-0285.
            let id = String(p.name.dropFirst(8).prefix(7))
            NSAttributedString(string: id, attributes: small).draw(at: CGPoint(x: x, y: y - cell - text))
        }
        y -= cell + text
        ctx.setFillColor(CGColor(gray: 0.4, alpha: 1)); ctx.fill(CGRect(x: 0, y: y - 4, width: w, height: 1))
    }
    NSGraphicsContext.current = nil
    let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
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
        // Write the measures of each photo.
        let table = ps.sorted { $0.name < $1.name }.map {
            String(format: "%@\t%.1f\t%.1f\t%.1f\t%.1f\t%.3f", $0.name, $0.widthMM, $0.heightMM, $0.borderMM, $0.cornerMM, $0.chroma)
        }.joined(separator: "\n")
        try? ("name\tlong\tshort\tborder\tcorner\tchroma\n" + table + "\n").write(toFile: "\(out)/measures.tsv", atomically: true, encoding: .utf8)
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
        // LINKAGE=complete uses the largest distance between two groups. The default is the mean distance.
        let complete = ProcessInfo.processInfo.environment["LINKAGE"] == "complete"
        var groups: [[Int]] = (0..<n).map { [$0] }
        while true {
            var best = Double.infinity, bi = -1, bj = -1
            for i in 0..<groups.count {
                for j in (i + 1)..<groups.count {
                    var s = 0.0, far = 0.0
                    for a in groups[i] { for b in groups[j] { s += d[a][b]; far = max(far, d[a][b]) } }
                    let avg = s / Double(groups[i].count * groups[j].count)
                    // With complete linkage, all photos of a group must be near each other.
                    let link = complete ? far : avg
                    if link < best { best = link; bi = i; bj = j }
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
        // Write all groups on sheets of 10 rows.
        let all = groups.filter { $0.count > 1 }.enumerated().map { ($0.offset + 1, $0.element.sorted { ps[$0].name < ps[$1].name }.map { ps[$0] }) }
        for (page, i) in stride(from: 0, to: all.count, by: 10).enumerated() {
            rows(Array(all[i..<min(i + 10, all.count)]), to: String(format: "%@/rows-%02d.jpg", out, page + 1))
        }
        // Write one sheet for each print type: the groups of the type in rows, then the photos without a group.
        // Row 0 holds the photos without a group.
        func type(_ p: Photo) -> String {
            "\(Int((p.widthMM / 2).rounded()) * 2)x\(Int((p.heightMM / 2).rounded()) * 2)-\(cornerType(p).map(String.init) ?? "u")-\(p.chroma < 0.02 ? "bw" : "c")"
        }
        var byType: [String: [(Int, [Photo])]] = [:]
        for (k, g) in all { byType[type(g[0]), default: []].append((k, g)) }
        for (t, list) in Dictionary(grouping: singles.map { ps[$0] }, by: type) {
            byType[t, default: []].append((0, list.sorted { $0.name < $1.name }))
        }
        for (t, list) in byType where list.map({ $0.1.count }).reduce(0, +) > 1 {
            rows(list, to: "\(out)/type-\(t).jpg")
        }
        if !singles.isEmpty {
            text += "Single (\(singles.count)): " + singles.map { ps[$0].name }.sorted().joined(separator: " ") + "\n"
            sheet(singles.map { ps[$0] }, title: "Photos without a group, \(singles.count)", to: "\(out)/singles.jpg")
        }
        try? text.write(toFile: "\(out)/groups.txt", atomically: true, encoding: .utf8)
        print(text)
    }
}
