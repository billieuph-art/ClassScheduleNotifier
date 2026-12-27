import SwiftData
import SwiftUI
import UIKit

@MainActor
struct CourseCardSource {
    let origin: AdditionOrigin
    let radius: CGFloat
}

/// Read the real card only when needed. Scrolling the timetable doesn't
/// publish a new frame for every course on every frame of the scroll.
struct WeekCourseButton<Label: View>: View {
    @State private var origin = AdditionOrigin()
    let radius: CGFloat
    let open: (CourseCardSource) -> Void
    @ViewBuilder var label: () -> Label

    var body: some View {
        Button { open(CourseCardSource(origin: origin, radius: radius)) } label: {
            label().background(origin.marker)
        }
        .buttonStyle(CardPress())
        .accessibilityIdentifier("weekCourse")
    }
}

/// Let the cover retain focus and accessibility ownership. Only its contents
/// animate, so a card in the last column follows exactly the same path back.
struct CourseCardPresentation: UIViewControllerRepresentable {
    let course: Course
    let feedback: AdditionFeedback
    let source: CourseCardSource
    let start: CGRect
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var model
    @Environment(\.locale) private var locale

    func makeUIViewController(context: Context) -> CourseCardController {
        let controller = CourseCardController(source: source, start: start, tint: UIColor(Color(hex: course.colorHex))) {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { dismiss() }
        }
        let content = CourseEditorView(course: course, feedback: feedback) { [weak controller] in
            controller?.close()
        }
        .environment(\.locale, locale)
        .modelContext(model)
        controller.install(UIHostingController(rootView: content), title: course.name, time: course.snapshot.timeText)
        return controller
    }

    func updateUIViewController(_ controller: CourseCardController, context: Context) {}
}

@MainActor
final class CourseCardController: UIViewController, UIGestureRecognizerDelegate {
    private let source: CourseCardSource
    private let start: CGRect
    private let finish: () -> Void
    private let surface = UIView()
    private let content = UIView()
    private let caption = UILabel()
    private let backdrop = CAGradientLayer()
    private var host: UIViewController!
    private var dragCard: CGRect?
    private var touchOrigin = CGPoint.zero
    private var horizontal = false
    private var formReady = false
    private var moving = false
    private var opened = false
    private var finished = false
    private var laidOut = CGSize.zero

    init(source: CourseCardSource, start: CGRect, tint: UIColor, finish: @escaping () -> Void) {
        self.source = source
        self.start = start
        self.finish = finish
        super.init(nibName: nil, bundle: nil)
        // A solid base prevents the grid's text showing through the form as
        // it is revealed. Keep the card hidden until its first layout is ready.
        surface.backgroundColor = UIColor(Color(uiColor: .systemBackground).mix(with: Color(uiColor: tint), by: 0.52))
        surface.alpha = 0
        surface.layer.cornerCurve = .continuous
        surface.clipsToBounds = true
    }
    required init?(coder: NSCoder) { nil }

    func install(_ editor: UIViewController, title: String, time: String) {
        host = editor
        view.backgroundColor = .clear
        view.accessibilityViewIsModal = true
        view.addSubview(surface)
        surface.addSubview(content)
        backdrop.startPoint = .zero
        backdrop.endPoint = CGPoint(x: 1, y: 1)
        content.layer.addSublayer(backdrop)
        let text = NSMutableAttributedString(string: title, attributes: [.font: UIFont.preferredFont(forTextStyle: .title2)])
        text.append(NSAttributedString(string: "\n" + time, attributes: [
            .font: UIFont.preferredFont(forTextStyle: .subheadline), .foregroundColor: UIColor.secondaryLabel
        ]))
        caption.attributedText = text
        caption.numberOfLines = 3
        caption.textAlignment = .center
        caption.isAccessibilityElement = false
        surface.addSubview(caption)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !view.bounds.isEmpty, view.bounds.size != laidOut else { return }
        laidOut = view.bounds.size
        content.bounds = view.bounds
        content.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        let defaults = UserDefaults.standard
        let theme = BackgroundTheme(rawValue: defaults.string(forKey: BackgroundTheme.key) ?? "") ?? .aurora
        let palette = theme.palette(dark: traitCollection.userInterfaceStyle == .dark,
                                    tint: defaults.string(forKey: BackgroundTheme.tintKey) ?? "7295ED")
        backdrop.colors = [0, 4, 8].map { UIColor(palette[$0]).cgColor }
        backdrop.frame = content.bounds
        caption.bounds.size = caption.sizeThatFits(CGSize(width: max(1, view.bounds.width - 48),
                                                           height: view.bounds.height * 0.5))
        caption.center = content.center
        if !moving, dragCard == nil { place(opened ? 1 : 0, card: localFrame(start)) }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !opened, !moving, !finished else { return }
        view.layoutIfNeeded()
        transition(opening: true, card: localFrame(start))
        // Commit the rounded card before SwiftUI lays out the form and loads
        // its date and color pickers. The compositor can keep moving meanwhile.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.085) { [weak self] in
            self?.showForm()
        }
    }

    private func showForm() {
        guard !finished, !formReady, host.parent == nil else { return }
        addChild(host)
        host.view.frame = content.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.backgroundColor = .clear
        host.view.alpha = 0
        content.addSubview(host.view)
        host.didMove(toParent: self)
        host.view.layoutIfNeeded()
        formReady = true
        UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.caption.alpha = 0
            self.host.view.alpha = 1
        } completion: { _ in
            self.caption.removeFromSuperview()
            self.backdrop.removeFromSuperlayer()
        }
    }

    private func localFrame(_ frame: CGRect) -> CGRect {
        view.convert(frame, from: view.window)
    }

    /// Use the same geometry for taps, continuous drags and the return to a draft.
    private func place(_ progress: CGFloat, card: CGRect) {
        let screen = view.bounds
        let center = CGPoint(x: screen.midX, y: screen.midY)
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * progress }
        let size = CGSize(width: mix(card.width, screen.width), height: mix(card.height, screen.height))
        surface.bounds = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                                width: size.width, height: size.height)
        surface.center = CGPoint(x: mix(card.midX, center.x), y: mix(card.midY, center.y))
        let displayRadius = min(36, view.window?.safeAreaInsets.bottom ?? 0)
        let radius = min(source.radius, min(card.width, card.height) / 2)
        surface.layer.cornerRadius = mix(radius, displayRadius)
        // Never squeeze the editor independently in X and Y.
        let scale = mix(max(0.62, min(1, max(card.width / screen.width, card.height / screen.height))), 1)
        content.transform = CGAffineTransform(scaleX: scale, y: scale)
        if caption.superview != nil {
            let fit = min(0.9, max(1, card.width - 8) / max(1, caption.bounds.width),
                          max(1, card.height - 8) / max(1, caption.bounds.height))
            let zoom = mix(fit, 1)
            caption.transform = CGAffineTransform(scaleX: zoom, y: zoom)
        }
    }

    private func transition(opening: Bool, card: CGRect, remaining: CGFloat? = nil) {
        guard !moving, !finished else { return }
        // Finish the distance left by the finger. Near an endpoint there is
        // no long tail waiting for an almost-complete animator to resume.
        let duration = remaining.map { 0.095 + 0.275 * Double($0).squareRoot() } ?? (opening ? 0.58 : 0.52)
        let timing: CAMediaTimingFunction
        if remaining != nil { timing = CAMediaTimingFunction(controlPoints: 0.16, 0.72, 0.25, 1) }
        else if opening { timing = CAMediaTimingFunction(controlPoints: 0.26, 0.12, 0.20, 1) }
        else { timing = CAMediaTimingFunction(controlPoints: 0.32, 0.04, 0.25, 1) }
        moving = true
        content.isUserInteractionEnabled = false
        if opening, remaining == nil {
            place(0, card: card)
            surface.alpha = 1
        }
        // Animate bounds as one CGRect. Splitting size and origin can leave
        // the first rendered frame off-centre, especially in the large list.
        func track(_ key: String, from: Any, to: Any) -> CABasicAnimation {
            let a = CABasicAnimation(keyPath: key)
            a.fromValue = from
            a.toValue = to
            a.duration = duration
            return a
        }
        func play(_ layer: CALayer, _ tracks: [CABasicAnimation]) {
            let group = CAAnimationGroup()
            group.animations = tracks
            group.duration = duration
            group.timingFunction = timing
            layer.add(group, forKey: "courseTransition")
        }
        let bounds = surface.bounds, center = surface.center, radius = surface.layer.cornerRadius
        let opacity = surface.layer.opacity, contentOpacity = content.layer.opacity
        let zoom = content.layer.transform, labelZoom = caption.layer.transform
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            guard let self else { return }
            self.moving = false
            self.opened = opening
            if opening {
                self.place(1, card: card)
                self.content.isUserInteractionEnabled = true
            } else {
                self.finished = true
                self.finish()
            }
        }
        place(opening ? 1 : 0, card: card)
        content.alpha = opening ? 1 : 0
        surface.alpha = opening ? 1 : 0
        let fade = track("opacity", from: opacity, to: surface.layer.opacity)
        if !opening {
            let part = min(1, 0.22 / max(Double(remaining ?? 1), 0.01))
            fade.beginTime = duration * (1 - part)
            fade.duration = duration * part
            fade.fillMode = .backwards
        }
        play(surface.layer, [track("bounds", from: bounds, to: surface.bounds),
                             track("position", from: center, to: surface.center),
                             track("cornerRadius", from: radius, to: surface.layer.cornerRadius), fade])
        play(content.layer, [track("transform", from: zoom, to: content.layer.transform),
                             track("opacity", from: contentOpacity, to: content.layer.opacity)])
        if caption.superview != nil {
            play(caption.layer, [track("transform", from: labelZoom, to: caption.layer.transform)])
            play(backdrop, [track("opacity", from: 0, to: 1)])
        }
        CATransaction.commit()
    }

    func close() {
        guard opened, !moving, dragCard == nil, !finished else { return }
        view.endEditing(true)
        transition(opening: false, card: localFrame(source.origin.frame ?? start))
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard opened, formReady, !moving, !finished, presentedViewController == nil,
              host.presentedViewController == nil else { return false }
        touchOrigin = touch.location(in: view)
        return touchOrigin.x <= 22 || touchOrigin.y <= view.safeAreaInsets.top + 58
    }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer, opened, !moving, !finished else { return false }
        let p = pan.location(in: view)
        // UIKit discounts the initial movement from translation. Remember
        // the actual touch-down so a swipe just inside the edge still counts.
        let dx = p.x - touchOrigin.x, dy = p.y - touchOrigin.y
        horizontal = dx > abs(dy)
        if horizontal { return touchOrigin.x <= 22 }
        return touchOrigin.y <= view.safeAreaInsets.top + 58 && dy > abs(dx)
    }

    // Only an initial touch on the edge or navigation bar is considered by
    // our pan. Ordinary scroll, wheel and text selection gestures remain local.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is UIPanGestureRecognizer && other.view is UIScrollView && other.view?.isDescendant(of: content) == true
    }

    @objc private func drag(_ pan: UIPanGestureRecognizer) {
        let delta = pan.translation(in: view)
        let velocity = pan.velocity(in: view)
        let distance = horizontal ? delta.x : delta.y
        let speed = horizontal ? velocity.x : velocity.y
        let length = max(1, horizontal ? view.bounds.width * 0.85 : view.bounds.height * 0.55)
        let amount = min(1, max(0, distance / length))
        if pan.state == .began {
            view.endEditing(true)
            dragCard = localFrame(source.origin.frame ?? start)
            content.isUserInteractionEnabled = false
        }
        guard let card = dragCard else { return }
        switch pan.state {
        case .began, .changed:
            place(1 - amount, card: card)
            content.alpha = 1 - amount
            surface.alpha = min(1, (1 - amount) / 0.22)
        case .ended, .cancelled, .failed:
            dragCard = nil
            let complete = pan.state == .ended && distance + speed * 0.14 > length * 0.38
            if complete { ClassioTouch.action() }
            transition(opening: !complete, card: card, remaining: complete ? (1 - amount) : amount)
        default: break
        }
    }
}
