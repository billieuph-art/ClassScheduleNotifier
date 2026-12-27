import CoreHaptics
import SwiftUI
import UIKit

/// Fire on an accepted change or action, never on a touch-down, a scroll,
/// or a model refresh. Success has its own two-beat hardware pattern below.
@MainActor
enum ClassioTouch {
    private static let tick = UISelectionFeedbackGenerator()
    private static let tap = UIImpactFeedbackGenerator(style: .light)
    private static var last = -Double.infinity

    private static func accept() -> Bool {
        let now = CACurrentMediaTime()
        guard now - last > 0.042 else { return false }
        last = now
        return true
    }

    static func selection() {
        guard accept() else { return }
        tick.selectionChanged()
        tick.prepare()
    }

    static func action() {
        guard accept() else { return }
        tap.impactOccurred(intensity: 0.55)
        tap.prepare()
    }
}

extension Binding where Value: Equatable {
    /// Wrapping the control's setter avoids pulsing when a screen is restored
    /// or an automatic change recalculates several dependent picker values.
    @MainActor func tactile() -> Binding<Value> {
        Binding(get: { wrappedValue }, set: { value, transaction in
            let previous = wrappedValue
            guard value != previous else { return }
            self.transaction(transaction).wrappedValue = value
            ClassioTouch.selection()
        })
    }
}

private enum SuccessTiming {
    // The second tap coincides with the turn from the short to the long stroke.
    static let draw = 0.39
    static let secondTap = draw * 0.33
    static let duration = 1.55
}

/// Capture the real toolbar control before the cover hides it. Each scene
/// uses its own source view; no global screen or key-window lookup is needed.
@MainActor
final class AdditionOrigin {
    fileprivate weak var view: UIView?

    var marker: some View {
        FeedbackMarker(origin: self).allowsHitTesting(false).accessibilityHidden(true)
    }

    var frame: CGRect? {
        guard let view, let window = view.window else { return nil }
        let rect = view.convert(view.bounds, to: window)
        guard !rect.isEmpty, window.bounds.contains(rect.centerPoint) else { return nil }
        return rect
    }
}

private extension CGRect {
    var centerPoint: CGPoint { CGPoint(x: midX, y: midY) }
}

private struct FeedbackMarker: UIViewRepresentable {
    let origin: AdditionOrigin
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        origin.view = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        origin.view = uiView
    }
}

@MainActor
final class AdditionFeedback {
    let origin = AdditionOrigin()
    private let editor = AdditionOrigin()
    private var pendingReturn: (() -> Void)?
    private var engine: CHHapticEngine?
    private var impact: UIImpactFeedbackGenerator?

    var anchor: some View { editor.marker.frame(width: 1, height: 1) }

    func prepare() {
        guard let window = editor.view?.window else { return }
        impact = UIImpactFeedbackGenerator(style: .rigid, view: window)
        impact?.prepare()
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            let engine = try self.engine ?? CHHapticEngine()
            engine.playsHapticsOnly = true
            engine.isAutoShutdownEnabled = true
            try engine.start()
            self.engine = engine
        } catch {
            engine = nil
        }
    }

    private func doubleTap() {
        // Schedule both transients on the hardware clock. Rebuilding the
        // timetable on the main thread must not change their separation.
        if let engine {
            func tap(_ time: TimeInterval, _ intensity: Float) -> CHHapticEvent {
                CHHapticEvent(eventType: .hapticTransient, parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.97)
                ], relativeTime: time)
            }
            do {
                let pattern = try CHHapticPattern(events: [tap(0, 0.84), tap(SuccessTiming.secondTap, 0.72)], parameters: [])
                let player = try engine.makePlayer(with: pattern)
                try player.start(atTime: CHHapticTimeImmediate)
                engine.notifyWhenPlayersFinished { _ in .stopEngine }
                return
            } catch {
                self.engine = nil
            }
        }
        if let impact {
            impact.impactOccurred(intensity: 0.84)
            impact.prepare()
            DispatchQueue.main.asyncAfter(deadline: .now() + SuccessTiming.secondTap) {
                impact.impactOccurred(intensity: 0.72)
            }
        }
    }

    func coverDidDismiss() {
        guard let play = pendingReturn else {
            impact = nil
            return
        }
        pendingReturn = nil
        // Leave SwiftUI's dismissal update before touching UIKit layout.
        DispatchQueue.main.async { [self] in
            play()
            impact = nil
        }
    }

    /// The store has committed. The system still owns the opening and
    /// interactive cancel transitions. Only a successful return uses this clock.
    func committed(to destination: CGRect?, dismiss: DismissAction) {
        guard let window = editor.view?.window else {
            dismiss()
            Task { await AppCoordinator.shared.refreshAll() }
            return
        }
        let reduced = UIAccessibility.isReduceMotionEnabled
        let frame = window.bounds
        var panel: UIView?
        if !reduced, let destination, frame.contains(destination.centerPoint),
           let snapshot = window.snapshotView(afterScreenUpdates: false) {
            // Keep the already-rendered editor visible while SwiftUI removes
            // the cover. The snapshot stays in memory only for the transition.
            let crop = UIView(frame: frame)
            crop.clipsToBounds = true
            crop.layer.cornerCurve = .continuous
            crop.layer.zPosition = 99
            snapshot.frame = crop.bounds
            crop.addSubview(snapshot)
            window.addSubview(crop)
            panel = crop
        }
        let message = L.t("添加成功")
        let toast = SuccessToast(message: message)
        window.endEditing(true)
        // Hold the still frame over the native dismissal. Starting the arc
        // before the cover is gone would expose a second copy underneath.
        pendingReturn = { [weak self] in
            toast.widthAnchor.constraint(lessThanOrEqualToConstant: window.bounds.width * 0.84).isActive = true
            toast.bounds.size = toast.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
            toast.center = window.bounds.centerPoint
            toast.autoresizingMask = [.flexibleTopMargin, .flexibleBottomMargin, .flexibleLeftMargin, .flexibleRightMargin]
            window.addSubview(toast)
            toast.layoutIfNeeded()
            toast.play(panel: panel, destination: self?.origin.frame ?? destination, reduce: reduced)
            self?.doubleTap()
            UIAccessibility.post(notification: .announcement, argument: message)
        }
        if panel != nil {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { dismiss() }
        } else {
            dismiss()
        }
    }
}

private final class SuccessToast: UIView {
    private let check = CAShapeLayer()
    private let wipe = CAGradientLayer()

    init(message: String) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityIdentifier = "additionSuccess"
        layer.zPosition = 100
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.11
        layer.shadowRadius = 18
        layer.shadowOffset = CGSize(width: 0, height: 6)

        let surface = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        surface.clipsToBounds = true
        surface.layer.cornerRadius = 27
        surface.layer.cornerCurve = .continuous
        surface.translatesAutoresizingMaskIntoConstraints = false
        addSubview(surface)

        let icon = UIView()
        check.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        let pen = UIBezierPath()
        pen.move(to: CGPoint(x: 6, y: 23))
        pen.addLine(to: CGPoint(x: 17, y: 34))
        pen.addLine(to: CGPoint(x: 38, y: 10))
        check.path = pen.cgPath
        check.fillColor = nil
        check.lineWidth = 5.5
        check.lineCap = .round
        check.lineJoin = .round
        check.strokeColor = UIColor.systemGreen.resolvedColor(with: traitCollection).cgColor
        icon.layer.addSublayer(check)
        wipe.frame = check.bounds
        wipe.startPoint = CGPoint(x: 0, y: 0.5)
        wipe.endPoint = CGPoint(x: 1, y: 0.5)
        wipe.colors = [UIColor.clear.cgColor, UIColor.clear.cgColor, UIColor.white.cgColor, UIColor.white.cgColor]
        wipe.locations = [0, 0, 0, 1]
        check.mask = wipe

        let title = UILabel()
        title.text = message
        title.textColor = .label
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        title.textAlignment = .center
        title.numberOfLines = 0
        let content = UIStackView(arrangedSubviews: [icon, title])
        content.axis = .vertical
        content.alignment = .center
        content.spacing = 6
        content.translatesAutoresizingMaskIntoConstraints = false
        surface.contentView.addSubview(content)
        NSLayoutConstraint.activate([
            surface.leadingAnchor.constraint(equalTo: leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: trailingAnchor),
            surface.topAnchor.constraint(equalTo: topAnchor),
            surface.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.topAnchor.constraint(equalTo: surface.contentView.topAnchor, constant: 18),
            content.bottomAnchor.constraint(equalTo: surface.contentView.bottomAnchor, constant: -21),
            content.leadingAnchor.constraint(equalTo: surface.contentView.leadingAnchor, constant: 24),
            content.trailingAnchor.constraint(equalTo: surface.contentView.trailingAnchor, constant: -24),
            icon.widthAnchor.constraint(equalToConstant: 44),
            icon.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func play(panel: UIView?, destination: CGRect?, reduce: Bool) {
        let length = UIAccessibility.isVoiceOverRunning || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            ? 2.05 : SuccessTiming.duration
        // One clock for the material, label, pen and feathered eraser. The
        // path increases monotonically in x, so the wipe follows the pen.
        func animate(_ layer: CALayer, _ key: String, _ values: [Any], _ times: [NSNumber]) {
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.values = values
            animation.keyTimes = times
            animation.duration = length
            if key == "strokeEnd" {
                animation.timingFunctions = [CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .linear)]
            } else if key == "locations" {
                animation.timingFunctions = [CAMediaTimingFunction(name: .linear),
                                             CAMediaTimingFunction(name: .easeIn),
                                             CAMediaTimingFunction(name: .easeOut)]
            } else {
                animation.timingFunctions = times.dropLast().map { _ in CAMediaTimingFunction(name: .easeInEaseOut) }
            }
            animation.fillMode = .both
            animation.isRemovedOnCompletion = false
            layer.add(animation, forKey: key)
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            panel?.removeFromSuperview()
            self?.removeFromSuperview()
            // Widget and reminder refreshes can be relatively expensive.
            // Do not compete with the return animation on the main thread.
            Task { await AppCoordinator.shared.refreshAll() }
        }
        if let panel, let destination {
            returnEditor(panel, to: destination, duration: length)
        }
        animate(layer, "opacity", [0, 1, 1, 0], [0, 0.125, 0.82, 1])
        if !reduce {
            animate(layer, "transform.scale", [0.84, 1.018, 1, 1, 0.92], [0, 0.16, 0.26, 0.78, 1])
            animate(check, "strokeEnd", [0, 1, 1], [0, NSNumber(value: SuccessTiming.draw / length), 1])
            let visible: [NSNumber] = [0, 0, 0, 1]
            let erased: [NSNumber] = [0, 1, 1, 1]
            let feather: [NSNumber] = [0, 0.34, 0.66, 1]
            animate(wipe, "locations", [visible, visible, feather, erased], [0, 0.74, 0.87, 1])
        }
        CATransaction.commit()
    }

    private func returnEditor(_ panel: UIView, to target: CGRect, duration: TimeInterval) {
        let start = panel.layer.position
        let end = target.centerPoint
        let bounds = panel.bounds
        let width = min(60, max(44, target.width))
        let scale = width / bounds.width
        // A single continuous arc, ending exactly at the toolbar control.
        // Crop the snapshot to a circle while scaling it uniformly, so text
        // never stretches to fit the shape of the button.
        let motion = CAKeyframeAnimation(keyPath: "position")
        let arc = UIBezierPath()
        arc.move(to: start)
        arc.addQuadCurve(to: end, controlPoint: CGPoint(x: start.x + (end.x - start.x) * 0.73,
                                                       y: start.y + (end.y - start.y) * 0.32))
        motion.path = arc.cgPath
        let zoom = CABasicAnimation(keyPath: "transform.scale")
        zoom.fromValue = 1
        zoom.toValue = scale
        let crop = CABasicAnimation(keyPath: "bounds")
        crop.fromValue = bounds
        crop.toValue = bounds.insetBy(dx: 0, dy: (bounds.height - bounds.width) / 2)
        let radius = CABasicAnimation(keyPath: "cornerRadius")
        radius.fromValue = min(40, bounds.width * 0.1)
        radius.toValue = bounds.width / 2
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.keyTimes = [0, 0.6, 0.9, 1]
        fade.values = [1, 1, 0.68, 0]
        let group = CAAnimationGroup()
        let tracks: [CAAnimation] = [motion, zoom, crop, radius, fade]
        for track in tracks { track.duration = duration }
        group.animations = tracks
        group.duration = duration
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.19, 0.55, 0.16, 1)
        group.isRemovedOnCompletion = false
        group.fillMode = .both
        panel.layer.add(group, forKey: "returnToButton")
    }
}
