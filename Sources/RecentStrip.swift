import AppKit
import SwiftUI

/// The photos of this session as a row of small prints, newest first, on a strip of film negative.
/// The strip shows all photos of the last scan. When they are more than `slots`, the prints come closer together and overlap.
/// Before the first scan, only the film shows. A click on a print opens it in Quick Look,
/// and the arrow keys then go through the other photos of the session.
struct RecentStrip: View {
    let model: ScanModel
    /// The number of prints that the strip shows at the least.
    static let slots = 5
    static let height: CGFloat = 64

    /// How far the film reaches past the strip on each side.
    static let filmOverhang: CGFloat = 40
    /// A small tilt for each photo, so the prints look laid down by hand.
    private static let tilts: [Double] = [-4, 3, -2, 4, -3]
    var body: some View {
        ZStack {
            // The film runs past the strip and is cut off at the same line as the edges of the buttons.
            // The frames do not follow the prints. The prints lie loosely on the film.
            FilmStrip()
                .frame(height: Self.height - 6)
                .padding(.horizontal, -Self.filmOverhang)
                .rotationEffect(.degrees(-1.5))
                .opacity(0.6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            prints
        }
        .frame(height: Self.height + 8)
    }

    /// The prints have their own identity, so a new print drops in and the older ones slide to the right.
    private var prints: some View {
        GeometryReader { geometry in
            let count = max(Self.slots, model.lastScanCount)
            let width = geometry.size.width / CGFloat(count)
            HStack(spacing: 0) {
                ForEach(Array(model.recent.prefix(count).enumerated()), id: \.element.id) { slot, scan in
                    photoPrint(scan.thumbnail.map { Image(decorative: $0, scale: 1) }, aspect: aspect(of: scan))
                        .modifier(OpenablePrint(model: model, file: scan.url))
                        .rotationEffect(.degrees(tilt(of: slot)))
                        .frame(width: width)
                        // A newer print lies on top of an older one.
                        .zIndex(Double(-slot))
                        // A print that goes to Photos flies into the Photos button below the strip.
                        .modifier(FlyAway(offset: model.flying.contains(scan.url)
                            ? flight(from: slot, width: width, stripWidth: geometry.size.width) : .zero))
                        .transition(.asymmetric(insertion: .scale(scale: 1.5).combined(with: .opacity),
                                                removal: .opacity))
                }
                Spacer(minLength: 0)
            }
            .frame(height: geometry.size.height)
        }
    }

    /// The way from a print to the Photos button. The button is the third from the right edge of the settings row,
    /// and the row is below the strip.
    private func flight(from slot: Int, width: CGFloat, stripWidth: CGFloat) -> CGSize {
        let button = (Sidebar.sideWidth - 6) / 2
        let target = CGPoint(x: stripWidth - button - 6 - button / 2, y: Self.height + 8 + 26 + 16)
        let start = CGPoint(x: (CGFloat(slot) + 0.5) * width, y: (Self.height + 8) / 2)
        return CGSize(width: target.x - start.x, height: target.y - start.y)
    }

    /// A photo keeps its tilt when newer photos push it to the right.
    private func tilt(of slot: Int) -> Double {
        Self.tilts[(model.recent.count - 1 - slot) % Self.tilts.count]
    }

    private func aspect(of scan: RecentScan) -> CGFloat {
        guard let image = scan.thumbnail, image.height > 0 else { return 0.75 }
        return CGFloat(image.width) / CGFloat(image.height)
    }

    /// A print with a white border and a soft shadow. The longer side fits in the strip height.
    private func photoPrint(_ image: Image?, aspect: CGFloat) -> some View {
        let long = Self.height - 8
        let size = aspect >= 1
            ? CGSize(width: long, height: long / aspect)
            : CGSize(width: long * aspect, height: long)
        return Group {
            if let image {
                image.resizable()
            } else {
                LinearGradient(colors: [Color(white: 0.55), Color(white: 0.35)], startPoint: .top, endPoint: .bottom)
            }
        }
        .frame(width: size.width, height: size.height)
        .padding(3)
        .background(Color(white: 0.95))
        .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
        .contentShape(Rectangle())
    }
}

/// Moves a print to a point and makes it small, as if it goes into a button.
struct FlyAway: ViewModifier {
    let offset: CGSize

    func body(content: Content) -> some View {
        let flying = offset != .zero
        content
            .scaleEffect(flying ? 0.2 : 1)
            .offset(offset)
            .opacity(flying ? 0.2 : 1)
    }
}

/// A click on a print opens its photo, and its menu offers the other ways to open it.
/// A photo that waits for Photos in the cache folder is not saved yet, so its print does not open.
struct OpenablePrint: ViewModifier {
    let model: ScanModel
    let file: URL

    func body(content: Content) -> some View {
        if model.canOpen(file) {
            content
                .overlay(FirstClick { model.open(file) })
                .contextMenu { OpenMenu(model: model, file: file) }
                .hoverHighlight()
                .help(file.lastPathComponent)
        } else {
            content
        }
    }
}

/// A strip of colour negative film: an orange-brown band with sprocket holes along both edges
/// and a row of frames between them. The frames are mostly see-through, so they come near the colour of the ground.
/// The frames and the holes have a fixed size. A wider strip shows more of the film, not wider frames.
/// The film is fixed at its middle, so it shows or hides the same amount at both ends.
struct FilmStrip: View {
    var body: some View {
        Canvas { context, size in
            let base = Color(red: 0.42, green: 0.25, blue: 0.13)
            let hole = Color(red: 0.12, green: 0.08, blue: 0.05)

            // The frames fill the band between the two margins. The even-odd rule leaves each frame open,
            // and a faint layer of the base colour then tints it.
            let margin = size.height * 0.16
            let gap: CGFloat = 4
            let frameHeight = size.height - 2 * margin - 4
            let width = frameHeight * 1.3
            // One frame sits at the middle. The others repeat from there to both ends.
            let period = width + gap
            var openings = Path()
            var left = (size.width / 2 - width / 2).truncatingRemainder(dividingBy: period) - period
            while left < size.width {
                openings.addPath(Path(roundedRect: CGRect(x: left, y: margin + 2, width: width, height: frameHeight),
                                      cornerRadius: 2))
                left += period
            }
            var band = Path(CGRect(origin: .zero, size: size))
            band.addPath(openings)
            context.fill(band, with: .color(base), style: FillStyle(eoFill: true))
            context.fill(openings, with: .color(base.opacity(0.35)))

            // The sprocket holes sit in a margin along each long edge.
            let holeSize = CGSize(width: margin * 0.7, height: margin * 0.55)
            let pitch = holeSize.width * 2
            var x = (size.width / 2 - holeSize.width / 2).truncatingRemainder(dividingBy: pitch) - pitch
            while x < size.width {
                for y in [(margin - holeSize.height) / 2, size.height - (margin + holeSize.height) / 2] {
                    let rect = CGRect(origin: CGPoint(x: x, y: y), size: holeSize)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(hole))
                }
                x += pitch
            }
        }
    }
}

/// The right-click menu of a saved photo. A click opens the photo in one place, and this menu offers the other places.
/// The file items show only when the file is in the chosen folder. A file in the cache folder is not for the user.
struct OpenMenu: View {
    let model: ScanModel
    let file: URL

    var body: some View {
        if model.handoff.isInLibrary(file) {
            Button("Avaa Kuvissa") { model.open(file) }
        }
        if model.isKeptFile(file) {
            Button("Avaa tiedosto") { model.quickLook = file }
            Button("Näytä Finderissa") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        }
    }
}
