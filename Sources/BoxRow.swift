import AppKit
import SwiftUI

struct BoxRow: View {
    let model: ScanModel
    let index: Int
    let box: CropBox

    /// The width of the scan bar in a row.
    static let sliderWidth: CGFloat = 170

    var body: some View {
        let selected = model.page.selection == box.id
        let file = model.page.scanned[box.id]
        let progress = model.scanning?.ids.contains(box.id) == true ? model.scanning : nil
        let locked = model.isLocked(box)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                // While the scan ends, the row keeps its name. The file name would show only for a moment,
                // because the row goes away when the scan ends.
                if let file, progress == nil {
                    Label(file.lastPathComponent, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                } else {
                    Text("Kuva \(index + 1)")
                        .fontWeight(selected ? .semibold : .regular)
                    Spacer()
                }
                if let progress {
                    // While the scanner works, a bar takes the place of the controls.
                    // One pass reads all boxes, so each bar fills while the scan line crosses its box.
                    let bounds = box.bounds
                    TimelineView(.animation) { timeline in
                        let readTo = progress.readTo(model.shownProgress(at: timeline.date))
                        ScanBar(fraction: min(1, max(0, (readTo - Double(bounds.y)) / Double(max(1, bounds.height)))))
                    }
                    .frame(width: Self.sliderWidth)
                    // The bar ends where the correction icons end, so the place of the bin stays empty.
                    .padding(.trailing, 34)
                } else {
                    Group {
                        restorePicker
                            // A gap keeps the correction icons apart from the delete button.
                            .padding(.trailing, 10)
                        Button {
                            model.page.selection = box.id
                            model.deleteSelected()
                        } label: {
                            // The click area reaches past the icon, up to the top and the bottom of the row,
                            // so the click does not need to hit the icon itself.
                            Image(systemName: "trash")
                                .frame(width: 36, height: 38)
                                .contentShape(Rectangle())
                                .deleteHover()
                                .padding(.vertical, -7)
                                .padding(.horizontal, -6)
                        }
                        .buttonStyle(.plain)
                        .help("Poista rajaus")
                    }
                    .disabled(locked)
                    .opacity(locked ? 0.4 : 1)
                }
            }
        }
        // The row has the height of its controls also when the scan bar takes their place.
        .frame(minHeight: 24)
        .padding(.horizontal, Sidebar.rowInset)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        // The pointer over the row shows its box in the preview with a highlight.
        .onHover { inside in
            if inside { model.hovered = box.id } else if model.hovered == box.id { model.hovered = nil }
        }
        // The selected row has the accent colour behind it, as a selected row in a list has.
        // A grouped form ignores a row background, so the row draws its own band past its insets.
        .background {
            // While the scanner works, the rows show no hover band.
            if selected || (model.hovered == box.id && !model.busy) {
                Rectangle()
                    .fill(selected ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.07))
            }
        }
        .onTapGesture {
            // A click on a scanned row opens its photo in Photos or its file in Quick Look.
            // A click on the selected row clears the selection.
            if let file {
                model.open(file)
            } else {
                model.page.selection = selected ? nil : box.id
            }
        }
        // Quick Look can have the key window. A scanned row then must open its file at the first click too.
        .overlay {
            if let file { FirstClick { model.open(file) } }
        }
        .help(file.map { "Avaa \($0.lastPathComponent)" } ?? "")
        .contextMenu {
            if let file { OpenMenu(model: model, file: file) }
        }
    }

    /// The correction of faded colours for this photo. The row first shows the correction that the app found.
    /// The chosen icon has a grey fill, not the accent colour.
    /// A system segmented control fills the chosen segment with the accent colour, which takes too much attention in each row.
    private var restorePicker: some View {
        let chosen = model.restoreKind(for: box)
        // The fills of the segments reach the edges of the control, so the control shows no box inside a box.
        return HStack(spacing: 0) {
            ForEach(FadeRestore.Kind.allCases) { kind in
                Button {
                    model.undoable("Valitse korjaus") { model.page.restoreChoices[box.id] = kind }
                } label: {
                    Image(systemName: kind.symbol)
                        .font(.system(size: 12))
                        .foregroundStyle(kind == chosen ? Color.primary : Color.secondary)
                        .frame(width: 28, height: 24)
                        .background(Rectangle()
                            .fill(kind == chosen ? Color.primary.opacity(0.18) : Color.clear))
                        .contentShape(Rectangle())
                        .iconHover(cornerRadius: 0)
                }
                .buttonStyle(.plain)
                .help(kind.label)
            }
        }
        .background(Color.primary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .help("Korjaus: \(model.restoreKind(for: box).label). Auto valitsee sen esikatselusta.")
    }
}

/// A thin bar that shows how far the scan line got over one box.
/// The system progress view animates each change and falls behind the line in the preview, so this bar draws the value at once.
struct ScanBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.25))
                Capsule().fill(Color.accentColor)
                    .frame(width: geometry.size.width * fraction)
            }
        }
        .frame(height: 4)
    }
}
