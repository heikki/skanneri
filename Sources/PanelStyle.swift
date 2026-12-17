import AppKit
import SwiftUI

/// The buttons under the boxes of the side bar. They have the same corners as the boxes,
/// and all of them have the same height.
struct PanelButtonStyle: ButtonStyle {
    static let height: CGFloat = 32
    /// The corner radius of a grouped form section.
    static let cornerRadius: CGFloat = 7
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        PanelButton(configuration: configuration, prominent: prominent)
    }

    private struct PanelButton: View {
        let configuration: ButtonStyleConfiguration
        let prominent: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: PanelButtonStyle.cornerRadius, style: .continuous)
            // A section footer gives a smaller font, so the label sets the body font again.
            configuration.label
                .font(.body)
                .lineLimit(1)
                .foregroundStyle(foreground)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: PanelButtonStyle.height)
                .background(shape.fill(fill))
                .contentShape(shape)
                .opacity(isEnabled ? 1 : 0.4)
                .onHover { hovering = $0 }
        }

        private var foreground: Color {
            if prominent { return .white }
            // A button that deletes turns red only under the pointer, like the delete button of a photo row.
            return configuration.role == .destructive && hovering && isEnabled ? .red : .primary
        }

        private var fill: Color {
            let pressed = configuration.isPressed
            if prominent { return Color.accentColor.opacity(pressed ? 0.75 : 1) }
            return Color.primary.opacity(pressed ? 0.16 : 0.09)
        }
    }
}

/// A click area that takes the first click also when its window is not the key window.
/// Quick Look takes the key window when it shows a photo. A SwiftUI tap gesture then gets no first click:
/// that click only makes the main window key, and the user must click again to show the next photo.
/// The area takes only the left mouse button. A right click or a control-click goes through to the context menu.
struct FirstClick: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> ClickView {
        let view = ClickView()
        view.action = action
        return view
    }

    func updateNSView(_ view: ClickView, context: Context) {
        view.action = action
    }

    final class ClickView: NSView {
        var action: (() -> Void)?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent,
                  [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type),
                  !event.modifierFlags.contains(.control) else { return nil }
            return super.hitTest(point)
        }

        // Keep the mouse-down here, so that the mouse-up comes to this view.
        override func mouseDown(with event: NSEvent) {}

        // Do the action only when the button comes up inside the area, as a button does.
        override func mouseUp(with event: NSEvent) {
            if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
        }
    }
}

/// Brightens a control while the pointer is over it.
struct HoverHighlight: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .brightness(hovering && isEnabled ? 0.12 : 0)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onHover { hovering = $0 }
    }
}

/// A grey fill behind a small icon button under the pointer. It shows which control of a photo row takes the click.
struct IconHover: ViewModifier {
    var cornerRadius: CGFloat = 4
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.primary.opacity(hovering && isEnabled ? 0.14 : 0)))
            .onHover { hovering = $0 }
    }
}

/// The delete button turns red under the pointer, with no box around it. The red tells that the click deletes.
struct DeleteHover: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .foregroundStyle(hovering && isEnabled ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onHover { hovering = $0 }
    }
}

extension View {
    func deleteHover() -> some View {
        modifier(DeleteHover())
    }

    func hoverHighlight() -> some View {
        modifier(HoverHighlight())
    }

    func iconHover(cornerRadius: CGFloat = 4) -> some View {
        modifier(IconHover(cornerRadius: cornerRadius))
    }
}
