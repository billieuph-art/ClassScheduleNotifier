import SwiftUI
import UIKit

/// The glass control is never the zoom snapshot. It stays at its real
/// size in the bar while the system zooms from an empty, colocated circle.
@MainActor @Observable
final class ToolbarZoom {
    fileprivate(set) var rect: CGRect = .zero
    @ObservationIgnored fileprivate weak var control: UIButton?

    func restore() {
        if let control { Self.set(control, hidden: false) }
    }

    private static func set(_ control: UIButton, hidden: Bool) {
        control.alpha = hidden ? 0 : 1
        control.transform = hidden ? CGAffineTransform(scaleX: 0.86, y: 0.86) : .identity
    }

    fileprivate func animate(_ coordinator: UIViewControllerTransitionCoordinator, opening: Bool) {
        guard let control else { return }
        // The source is outside the presentation container. Registering it
        // with the coordinator lets an interrupted swipe scrub in reverse.
        coordinator.animateAlongsideTransition(in: control, animation: { context in
            UIView.animateKeyframes(withDuration: context.transitionDuration, delay: 0,
                                    options: [.beginFromCurrentState, .allowUserInteraction, .calculationModeLinear]) {
                UIView.addKeyframe(withRelativeStartTime: opening ? 0 : 0.84,
                                   relativeDuration: opening ? 0.18 : 0.16) {
                    Self.set(control, hidden: opening)
                }
            }
        }, completion: { context in
            Self.set(control, hidden: opening != context.isCancelled)
        })
    }
}

struct ToolbarGlassButton: View {
    let zoom: ToolbarZoom
    let symbol: String
    let title: String
    let identifier: String
    let action: () -> Void

    var body: some View {
        Control(owner: self)
            .frame(width: 44, height: 44)
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { value in
                // Only a layout change should move the source. Ignore the
                // scaled parent during zoom and fractional press jitter.
                guard abs(value.width - 44) < 0.05, abs(value.height - 44) < 0.05,
                      zoom.rect.isEmpty || abs(value.midX - zoom.rect.midX) > 0.5
                        || abs(value.midY - zoom.rect.midY) > 0.5 else { return }
                zoom.rect = value
            }
    }

    private struct Control: UIViewRepresentable {
        let owner: ToolbarGlassButton
        final class Handler {
            var action: (() -> Void)?
            weak var button: UIButton?
        }
        func makeCoordinator() -> Handler { Handler() }
        func makeUIView(context: Context) -> UIView {
            var config = UIButton.Configuration.glass()
            config.cornerStyle = .capsule
            config.baseForegroundColor = .label
            config.contentInsets = .zero
            let symbol = UIImage.SymbolConfiguration(pointSize: 19, weight: .medium)
            config.image = UIImage(systemName: owner.symbol, withConfiguration: symbol)
            let button = UIButton(configuration: config, primaryAction: UIAction { [weak handler = context.coordinator] _ in
                handler?.action?()
            })
            let host = UIView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
            button.frame = host.bounds
            button.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            host.addSubview(button)
            context.coordinator.button = button
            return host
        }
        func updateUIView(_ view: UIView, context: Context) {
            context.coordinator.action = owner.action
            guard let button = context.coordinator.button else { return }
            owner.zoom.control = button
            button.accessibilityIdentifier = owner.identifier
            button.accessibilityLabel = owner.title
        }
    }
}

/// Listen to the zoom itself. Tapping can precede first layout by several
/// frames, and onDismiss can be much later than the visible landing.
struct ZoomTransition: UIViewControllerRepresentable {
    let toolbar: ToolbarZoom?
    let onLanding: () -> Void

    func makeUIViewController(context: Context) -> Observer { Observer() }
    func updateUIViewController(_ observer: Observer, context: Context) {
        observer.toolbar = toolbar
        observer.onLanding = onLanding
    }

    final class Observer: UIViewController {
        weak var toolbar: ToolbarZoom?
        var onLanding: (() -> Void)?
        private var landing: Task<Void, Never>?

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
        }
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            landing?.cancel()
            if let coordinator = transitionCoordinator,
               coordinator.viewController(forKey: .to)?.isBeingPresented == true {
                toolbar?.animate(coordinator, opening: true)
            }
        }
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            guard let coordinator = transitionCoordinator,
                  coordinator.viewController(forKey: .from)?.isBeingDismissed == true else { return }
            if let toolbar {
                toolbar.animate(coordinator, opening: false)
            } else if !coordinator.isInteractive {
                // Keep the old layout just long enough to reach the tapped card.
                // SwiftUI may keep the cover alive well past the visible zoom.
                coordinator.animate(alongsideTransition: { [weak self] context in
                    let duration = context.transitionDuration
                    self?.landing = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(duration))
                        guard !Task.isCancelled else { return }
                        self?.onLanding?()
                    }
                }, completion: { [weak self] context in
                    self?.landing?.cancel()
                    if !context.isCancelled { self?.onLanding?() }
                })
            }
        }
    }
}

extension View {
    func toolbarZoomSource<ID: Hashable>(_ id: ID, rect: CGRect, in space: Namespace.ID) -> some View {
        overlay {
            if !rect.isEmpty {
                GeometryReader { proxy in
                    let origin = proxy.frame(in: .global).origin
                    let diameter = min(rect.width, rect.height)
                    Circle()
                        .fill(Color(uiColor: .systemBackground).opacity(0.001))
                        .frame(width: diameter, height: diameter)
                        .matchedTransitionSource(id: id, in: space) { source in
                            source.clipShape(.rect(cornerRadius: diameter / 2, style: .circular))
                        }
                        .position(x: rect.midX - origin.x, y: rect.midY - origin.y)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }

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
        content.animation(.spring(duration: 0.43, bounce: 0.19).delay(0.045 * Double(order))) { layer in
            layer.opacity(visible ? 1 : 0.08)
                .offset(y: visible ? 0 : 10)
        }
    }
}
