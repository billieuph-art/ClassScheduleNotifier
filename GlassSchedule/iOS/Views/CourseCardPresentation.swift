import SwiftUI

/// Keep the native toolbar button and its feedback. Attach the match to its
/// layout, not its SF Symbol, so the glyph never grows to fill the window.
struct ToolbarZoomLabel<ID: Hashable>: View {
    let symbol: String
    let source: ID
    let space: Namespace.ID

    var body: some View {
        Image(systemName: symbol)
            .frame(minWidth: 36, minHeight: 36)
            .contentShape(.rect)
            .cardZoomSource(source, in: space, radius: .infinity)
    }
}

extension View {
    /// Give the system zoom a live source rect, without also scaling the
    /// original card's glass, text and symbols over the destination. Clip only
    /// the anchor: a tall course can extend well beyond its scroll viewport.
    func cardZoomSource<ID: Hashable>(_ id: ID, in space: Namespace.ID, radius: CGFloat) -> some View {
        overlay {
            GeometryReader { proxy in
                let bounds = CGRect(origin: .zero, size: proxy.size)
                let rect = proxy.bounds(of: .scrollView).map { bounds.intersection($0) } ?? bounds
                if !rect.isEmpty {
                    // SwiftUI elides Color.clear and UIKit then zooms from
                    // the centre. A nonzero alpha below 1/255 keeps it
                    // without painting a pale stripe across a dark list row.
                    Color(uiColor: .systemBackground).opacity(0.001)
                        .frame(width: rect.width, height: rect.height)
                        .motionSource(id, in: space, radius: min(radius, rect.width / 2, rect.height / 2))
                        .position(x: rect.midX, y: rect.midY)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// One arrival per presentation. Scrolling, editing and cancelling a
    /// swipe do not start another sequence.
    func glassEntrance() -> some View {
        modifier(GlassEntrance())
    }

    func glassStage(_ order: Int) -> some View {
        modifier(GlassStage(order: order))
    }
}

private extension EnvironmentValues {
    @Entry var glassContentVisible = true
}

private struct GlassEntrance: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var appeared = false

    func body(content: Content) -> some View {
        content
            .environment(\.glassContentVisible, appeared || reduce || voiceOver)
            .onAppear { appeared = true }
    }
}

private struct GlassStage: ViewModifier {
    @Environment(\.glassContentVisible) private var visible
    let order: Int

    func body(content: Content) -> some View {
        // Isolate opacity and translation from the initial layout of the rows.
        content.animation(.smooth(duration: 0.3).delay(0.055 * Double(order))) { layer in
            layer.opacity(visible ? 1 : 0.08)
                .offset(y: visible ? 0 : 7)
        }
    }
}
