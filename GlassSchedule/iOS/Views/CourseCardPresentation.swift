import SwiftData
import SwiftUI
import UIKit

/// A plain toolbar Label can be converted to a UIBarButtonItem, leaving
/// a background attached to the Button without a view in the window.
/// Measure the actual symbol's hit area inside the label instead.
struct CourseToolbarButton: View {
    let title: String
    let symbol: String
    let origin: AdditionOrigin
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(minWidth: 36, minHeight: 36)
                .contentShape(.rect)
                .background(origin.marker)
        }
        .accessibilityLabel(Text(title))
    }
}

/// Measure the button only on demand, after any scrolling or reflow.
struct CourseSourceButton<Label: View>: View {
    @State private var origin = AdditionOrigin()
    let identifier: String
    let open: (AdditionOrigin) -> Void
    @ViewBuilder var label: () -> Label

    var body: some View {
        Button { open(origin) } label: {
            label().background(origin.marker)
        }
        .buttonStyle(CardPress())
        .accessibilityIdentifier(identifier)
    }
}

/// Cancel closes the visible form. After saving a new entry the success
/// overlay owns the return, so dismiss the underlying cover directly.
@MainActor
struct CourseCoverActions {
    let close: () -> Void
    let dismiss: DismissAction
}

@MainActor
struct CourseRoute: Identifiable {
    enum Page { case edit(Course), add, importTable }
    let id = UUID()
    let page: Page
    let source: AdditionOrigin
    let start: CGRect?
    let returnFrame: CGRect?

    static func present(_ page: Page, from source: AdditionOrigin, reduce: Bool,
                        in selection: Binding<CourseRoute?>, successFrame: CGRect? = nil) {
        guard selection.wrappedValue == nil else { return }
        ClassioTouch.action()
        let frame = source.frame
        let route = CourseRoute(page: page, source: source, start: reduce ? nil : frame,
                                returnFrame: successFrame ?? frame)
        guard route.start != nil else {
            selection.wrappedValue = route
            return
        }
        // Only the contents animate. A second system transition would move
        // the point from which the circle is being revealed.
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { selection.wrappedValue = route }
    }

    @ViewBuilder
    func screen(feedback: AdditionFeedback, cover: CourseCoverActions? = nil) -> some View {
        switch page {
        case .edit(let course):
            CourseEditorView(course: course, feedback: feedback, cover: cover)
        case .add:
            CourseEditorView(course: nil, feedback: feedback, returnFrame: returnFrame, cover: cover)
        case .importTable:
            ImportView(feedback: feedback, returnFrame: returnFrame, cover: cover)
        }
    }
}

extension View {
    func courseCover(item: Binding<CourseRoute?>, feedback: AdditionFeedback) -> some View {
        fullScreenCover(item: item, onDismiss: feedback.coverDidDismiss) { route in
            if let start = route.start {
                CourseCardPresentation(route: route, feedback: feedback, start: start)
                    .ignoresSafeArea()
                    .presentationBackground(.clear)
                    .interactiveDismissDisabled()
            } else {
                route.screen(feedback: feedback)
            }
        }
    }
}

private struct CourseCardPresentation: UIViewControllerRepresentable {
    let route: CourseRoute
    let feedback: AdditionFeedback
    let start: CGRect
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var model
    @Environment(\.locale) private var locale

    func makeUIViewController(context: Context) -> CourseCardController {
        let controller = CourseCardController(source: route.source, start: start) {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { dismiss() }
        }
        let actions = CourseCoverActions(close: { [weak controller] in controller?.close() }, dismiss: dismiss)
        let content = route.screen(feedback: feedback, cover: actions)
            .environment(\.locale, locale)
            .modelContext(model)
        controller.install(UIHostingController(rootView: content), page: route.page)
        return controller
    }

    func updateUIViewController(_ controller: CourseCardController, context: Context) {}
}

/// Keep the viewport and the origin fixed. Every point at distance d is
/// reached at the same instant, regardless of the direction from the icon.
@MainActor
final class CourseReveal {
    private let mask = CAGradientLayer()
    private let solid: CGFloat = 0.966

    init() {
        mask.type = .radial
        mask.startPoint = CGPoint(x: 0.5, y: 0.5)
        mask.endPoint = CGPoint(x: 1, y: 1)
        mask.colors = [UIColor.black.cgColor, UIColor.clear.cgColor]
    }

    func attach(to view: UIView, center: CGPoint) {
        let bounds = view.bounds
        let dx = max(abs(bounds.minX - center.x), abs(bounds.maxX - center.x))
        let dy = max(abs(bounds.minY - center.y), abs(bounds.maxY - center.y))
        // The solid part must clear even the farthest pixel before detaching.
        let radius = (hypot(dx, dy) + 1) / solid
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
        mask.position = center
        view.layer.mask = mask
        CATransaction.commit()
    }

    private func stops(_ fraction: CGFloat) -> [NSNumber] {
        [NSNumber(value: Double(fraction * solid)), NSNumber(value: Double(fraction))]
    }

    func set(_ fraction: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.locations = stops(fraction)
        CATransaction.commit()
    }

    func animate(from start: CGFloat, to end: CGFloat, duration: TimeInterval) {
        let wave = CABasicAnimation(keyPath: "locations")
        wave.fromValue = stops(start)
        wave.toValue = stops(end)
        wave.duration = duration
        wave.timingFunction = CAMediaTimingFunction(name: .linear)
        set(end)
        mask.add(wave, forKey: "courseReveal")
    }
}

/// Core Animation can reveal this lightweight first frame while SwiftUI
/// mounts its native pickers. Draw the selected values in their final rows,
/// without copying a previous course's image or creating duplicate controls.
private final class CoursePageOutline: UIView {
    private let title: String
    private let isImport: Bool
    private let course: CourseSnapshot?
    private let weekRange: ClosedRange<Int>?

    init(page: CourseRoute.Page) {
        switch page {
        case .edit(let selected):
            title = L.t("编辑课程")
            isImport = false
            course = selected.snapshot
            weekRange = selected.weekRange
        case .add:
            title = L.t("添加课程")
            isImport = false
            course = nil
            weekRange = nil
        case .importTable:
            title = L.t("导入课程表")
            isImport = true
            course = nil
            weekRange = nil
        }
        super.init(frame: .zero)
        isOpaque = false
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { nil }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        let width = bounds.width
        let top = (window?.safeAreaInsets.top ?? safeAreaInsets.top) + 22
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
        let head = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traitCollection)
        let small = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection)
        let row = max(52, ceil(font.lineHeight) + 31)
        let panel = UIColor.secondarySystemGroupedBackground.withAlphaComponent(isImport ? 0.36 : 0.94)

        func label(_ text: String, y: CGFloat, left: CGFloat = 40, right: CGFloat = 40,
                   face: UIFont? = nil, color: UIColor = .label, align: NSTextAlignment = .natural) {
            let face = face ?? font
            let style = NSMutableParagraphStyle()
            style.alignment = align
            style.lineBreakMode = .byTruncatingTail
            let frame = CGRect(x: left, y: y - face.lineHeight / 2, width: max(1, width - left - right),
                               height: ceil(face.lineHeight))
            (text as NSString).draw(in: frame, withAttributes: [
                .font: face, .foregroundColor: color, .paragraphStyle: style
            ])
        }
        func group(_ y: CGFloat, height: CGFloat) {
            let inset: CGFloat = isImport ? 16 : 20
            panel.setFill()
            UIBezierPath(roundedRect: CGRect(x: inset, y: y, width: width - 2 * inset, height: height),
                         cornerRadius: isImport ? 22 : 24).fill()
        }

        label(title, y: top, left: 68, right: 68, face: head, align: .center)
        // Allow the native views to do their own multi-line accessibility layout.
        guard !traitCollection.preferredContentSizeCategory.isAccessibilityCategory else { return }
        var y = top + 50
        if isImport {
            for source in ImportView.Source.allCases {
                let item = source.label
                let height = max(76, ceil(head.lineHeight + small.lineHeight) + 38)
                let mid = y + height / 2
                group(y, height: height)
                let symbol = UIImage(systemName: item.icon, withConfiguration: UIImage.SymbolConfiguration(textStyle: .title2))
                if let image = symbol?.withTintColor(.label, renderingMode: .alwaysOriginal) {
                    image.draw(at: CGPoint(x: 54 - image.size.width / 2, y: mid - image.size.height / 2))
                }
                label(item.title, y: mid - small.lineHeight / 2 - 1, left: 90, face: head)
                label(item.detail, y: mid + head.lineHeight / 2 + 1, left: 90, face: small, color: .secondaryLabel)
                y += height + 14
            }
            return
        }

        let major = StudyLabels.major(course?.major ?? SharedSettings.defaultMajor)
        let fields = [(course?.name ?? "", "课程名称"), (course?.classroom ?? "", "教室"),
                      (course?.teacher ?? "", "教师"), (major, "专业（用于资料归档文件夹）"), (L.t("颜色"), "")]
        label(L.t("课程"), y: y, color: .secondaryLabel)
        y += 22
        group(y, height: row * 5 + 6)
        for (i, field) in fields.enumerated() {
            label(field.0.isEmpty ? L.t(field.1) : field.0, y: y + row * (CGFloat(i) + 0.5),
                  color: field.0.isEmpty ? .placeholderText : .label)
        }
        y += 5 * row + 40
        label(L.t("时间"), y: y, color: .secondaryLabel)
        y += 22
        group(y, height: row * 5 + 28)
        let times = PeriodTable.initialInterval(in: SharedSettings.periodSlots)
        let first = course?.startPeriod ?? times.first
        let last = course?.endPeriod ?? times.last
        let details = [
            ("星期", L.day(course?.weekday ?? 1)),
            ("开始节次", first > 0 ? L.t("第{0}节", first) : L.t("不设节次（自定义时间）")),
            ("结束节次", last > 0 ? L.t("第{0}节", last) : L.t("不设节次")),
            ("上课时间", TimeFormat.string(course?.startMinutes ?? times.start)),
            ("下课时间", TimeFormat.string(course?.endMinutes ?? times.end))
        ]
        for (i, field) in details.enumerated() {
            let middle = y + row * (CGFloat(i) + 0.5) + CGFloat([0, 0, 0, 7, 20][i])
            let key = L.t(field.0)
            let leftWidth = (key as NSString).size(withAttributes: [.font: font]).width
            label(key, y: middle)
            if leftWidth + 132 < width {
                label(field.1, y: middle, left: 48 + leftWidth, right: i < 3 ? 58 : 48,
                      color: i < 3 ? .secondaryLabel : .label, align: .right)
            }
        }
        y += row * 5 + 62
        label(L.t("周次归属"), y: y, color: .secondaryLabel)
        group(y + 22, height: row * 3 + 6)
        label(WeeksParser.display(course?.weeks ?? [], range: weekRange),
              y: y + 45, face: small, color: .secondaryLabel)
    }
}

@MainActor
private final class CourseCardController: UIViewController, UIGestureRecognizerDelegate {
    private let source: AdditionOrigin
    private let start: CGRect
    private let finish: () -> Void
    private let surface = UIView()
    private let reveal = CourseReveal()
    private var outline: CoursePageOutline?
    private let backdrop = CAGradientLayer()
    private var host: UIViewController!
    private var touchOrigin = CGPoint.zero
    private var horizontal = false
    private var dragProgress: CGFloat?
    private var formReady = false
    private var moving = false
    private var opened = false
    private var finished = false
    private var laidOut = CGSize.zero

    init(source: AdditionOrigin, start: CGRect, finish: @escaping () -> Void) {
        self.source = source
        self.start = start
        self.finish = finish
        super.init(nibName: nil, bundle: nil)
        surface.backgroundColor = .systemBackground
        surface.isHidden = true
    }
    required init?(coder: NSCoder) { nil }

    func install(_ editor: UIViewController, page: CourseRoute.Page) {
        host = editor
        view.backgroundColor = .clear
        view.accessibilityViewIsModal = true
        view.addSubview(surface)
        backdrop.startPoint = .zero
        backdrop.endPoint = CGPoint(x: 1, y: 1)
        surface.layer.addSublayer(backdrop)
        let outline = CoursePageOutline(page: page)
        self.outline = outline
        surface.addSubview(outline)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !view.bounds.isEmpty, view.bounds.size != laidOut else { return }
        laidOut = view.bounds.size
        surface.frame = view.bounds
        let defaults = UserDefaults.standard
        let theme = BackgroundTheme(rawValue: defaults.string(forKey: BackgroundTheme.key) ?? "") ?? .aurora
        let palette = theme.palette(dark: traitCollection.userInterfaceStyle == .dark,
                                    tint: defaults.string(forKey: BackgroundTheme.tintKey) ?? "7295ED")
        backdrop.colors = [0, 4, 8].map { UIColor(palette[$0]).cgColor }
        backdrop.frame = surface.bounds
        outline?.frame = surface.bounds
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !opened, !moving, !finished else { return }
        view.layoutIfNeeded()
        transition(opening: true)
        // Submit the wave to the compositor before SwiftUI loads date and
        // color pickers. It keeps advancing even during a cold form layout.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.023) { [weak self] in
            self?.showForm()
        }
    }

    private func showForm() {
        guard !finished, !formReady, host.parent == nil else { return }
        addChild(host)
        host.view.frame = surface.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.backgroundColor = .clear
        host.view.alpha = 0
        surface.addSubview(host.view)
        host.didMove(toParent: self)
        host.view.layoutIfNeeded()
        formReady = true
        // Placeholders stay below the live form until its layout is committed.
        // Never wait for the wave to finish before revealing a ready editor.
        UIView.animate(withDuration: 0.19, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.host.view.alpha = 1
        } completion: { _ in
            self.outline?.removeFromSuperview()
            self.outline = nil
            self.backdrop.removeFromSuperlayer()
        }
    }

    private func attachReveal(opening: Bool) {
        let rect = opening ? start : source.frame ?? start
        let point = surface.convert(CGPoint(x: rect.midX, y: rect.midY), from: surface.window)
        reveal.attach(to: surface, center: point)
    }

    private func transition(opening: Bool, from progress: CGFloat? = nil) {
        guard !moving, !finished else { return }
        moving = true
        surface.isUserInteractionEnabled = false
        let initial = progress ?? (opening ? 0 : 1)
        let end: CGFloat = opening ? 1 : 0
        let duration = max(0.07, Double(abs(end - initial)) * (opening ? 0.55 : 0.49))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            guard let self else { return }
            self.moving = false
            self.opened = opening
            if opening {
                self.surface.layer.mask = nil
                self.surface.isUserInteractionEnabled = true
            } else {
                self.finished = true
                self.surface.isHidden = true
                self.finish()
            }
        }
        if progress == nil {
            attachReveal(opening: opening)
            if opening { surface.isHidden = false }
        }
        reveal.animate(from: initial, to: end, duration: duration)
        CATransaction.commit()
    }

    func close() {
        guard opened, !moving, dragProgress == nil, !finished else { return }
        view.endEditing(true)
        transition(opening: false)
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
        other is UIPanGestureRecognizer && other.view is UIScrollView && other.view?.isDescendant(of: surface) == true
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
            attachReveal(opening: false)
            surface.isUserInteractionEnabled = false
            dragProgress = 1
        }
        guard let progress = dragProgress else { return }
        switch pan.state {
        case .began, .changed:
            dragProgress = 1 - amount
            reveal.set(1 - amount)
        case .ended, .cancelled, .failed:
            dragProgress = nil
            // Continue at the last actually drawn radius, even when UIKit
            // delivers a different translation with the final touch sample.
            let complete = pan.state == .ended && distance + speed * 0.14 > length * 0.38
            if complete { ClassioTouch.action() }
            transition(opening: !complete, from: progress)
        default: break
        }
    }
}
