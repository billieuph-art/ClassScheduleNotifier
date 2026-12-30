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
            guard let button = context.coordinator.button else { return }
            // SwiftUI also builds short-lived copies to measure toolbar items.
            // Bind only the tapped control, never a detached layout copy.
            context.coordinator.action = { [weak button, zoom = owner.zoom, action = owner.action] in
                zoom.control = button
                action()
            }
            button.accessibilityIdentifier = owner.identifier
            button.accessibilityLabel = owner.title
        }
    }
}

/// Preparing a form can take several display frames. Start the content
/// reveal with the system zoom, after the form has been measured.
@MainActor @Observable
private final class ZoomArrival {
    var started = false
}

private struct ZoomSurface: ViewModifier {
    let toolbar: ToolbarZoom?
    let onLanding: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var arrival = ZoomArrival()

    func body(content: Content) -> some View {
        content
            .environment(\.zoomArrival, reduce || voiceOver ? nil : arrival)
            .background {
                if !reduce {
                    ZoomTransition(toolbar: toolbar, onStart: { arrival.started = true }, onLanding: onLanding)
                        .frame(width: 0, height: 0)
                }
            }
    }
}

/// Listen to the zoom itself. Tapping can precede first layout by several
/// frames, and onDismiss can be much later than the visible landing.
private struct ZoomTransition: UIViewControllerRepresentable {
    let toolbar: ToolbarZoom?
    let onStart: () -> Void
    let onLanding: () -> Void

    func makeUIViewController(context: Context) -> Observer { Observer() }
    func updateUIViewController(_ observer: Observer, context: Context) {
        observer.toolbar = toolbar
        observer.onStart = onStart
        observer.onLanding = onLanding
    }

    final class Observer: UIViewController {
        weak var toolbar: ToolbarZoom?
        var onStart: (() -> Void)?
        var onLanding: (() -> Void)?
        private var landing: Task<Void, Never>?

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
        }
        private var started = false
        private func begin() {
            guard !started, let onStart else { return }
            started = true
            // Don't mutate SwiftUI state inside a UIKit layout pass.
            Task { @MainActor in onStart() }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            begin()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            landing?.cancel()
            if let coordinator = transitionCoordinator,
               coordinator.viewController(forKey: .to)?.isBeingPresented == true {
                toolbar?.animate(coordinator, opening: true)
                if coordinator.animate(alongsideTransition: { [weak self] _ in self?.begin() }, completion: nil) {
                    return
                }
            }
            begin()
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
    func zoomSurface(toolbar: ToolbarZoom?, onLanding: @escaping () -> Void) -> some View {
        modifier(ZoomSurface(toolbar: toolbar, onLanding: onLanding))
    }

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
    @Entry var zoomArrival: ZoomArrival? = nil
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
    @Environment(\.zoomArrival) private var arrival
    let order: Int

    func body(content: Content) -> some View {
        // Observe the presentation only in each visual effect. Updating the
        // navigation stack here would measure every form control a second time.
        let shown = visible && (arrival?.started ?? true)
        content.animation(.spring(duration: 0.43, bounce: 0.19).delay(0.045 * Double(order))) { layer in
            layer.opacity(shown ? 1 : 0.08)
                .offset(y: shown ? 0 : 10)
        }
    }
}
