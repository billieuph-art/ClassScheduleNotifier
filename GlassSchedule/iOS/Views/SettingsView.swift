import SwiftData
import SwiftUI
import UIKit

struct SettingsView: View {
    @Namespace private var motion
    @AppStorage(L.key) private var language = ""
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Query private var courses: [Course]

    @AppStorage(SharedSettings.Key.semesterStart, store: SharedSettings.defaults) private var semesterStartRaw: Double = 0
    @AppStorage(SharedSettings.Key.reminderMinutes, store: SharedSettings.defaults) private var reminderMinutes = 20
    @AppStorage(SharedSettings.Key.autoLiveActivity, store: SharedSettings.defaults) private var autoLiveActivity = true
    @AppStorage(SharedSettings.Key.autoClassifyPhotos, store: SharedSettings.defaults) private var autoClassifyPhotos = true
    @AppStorage(SharedSettings.Key.photoToleranceMinutes, store: SharedSettings.defaults) private var tolerance = 10
    @AppStorage(SharedSettings.Key.onlyStudyPhotos, store: SharedSettings.defaults) private var onlyStudyPhotos = true
    @AppStorage(SharedSettings.Key.useAppleIntelligence, store: SharedSettings.defaults) private var useAI = true
    @AppStorage(SharedSettings.Key.exportToFiles, store: SharedSettings.defaults) private var exportToFiles = true
    @AppStorage(SharedSettings.Key.showWeekend, store: SharedSettings.defaults) private var showWeekend = false

    @State private var confirmClear = false
    @State private var notificationStatus = L.t("检查中…")
    @State private var permissionAlert: String?
    @State private var openSettingsAfterAlert = false
    @State private var liveActivityAlert: String?
    @State private var saveError: String?

    private var semesterStart: Binding<Date> {
        // Existing settings may contain the first teaching date, even a Sunday.
        // Show the same Monday that the weekly timetable uses as its origin.
        func monday(_ date: Date) -> Date {
            SemesterCalendar.semesterStart(forTeachingWeek: 1, referenceDate: date) ?? date
        }
        return Binding(get: { monday(Date(timeIntervalSinceReferenceDate: semesterStartRaw)) },
                       set: { semesterStartRaw = monday($0).timeIntervalSinceReferenceDate })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ThemeLink(space: motion)
                    Picker(L.t("语言"), selection:$language.tactile()) {
                        Text(L.t("跟随系统")).tag("")
                        ForEach(L.languages.indices, id:\.self) { index in
                            Text(verbatim:L.names[index]).tag(L.languages[index])
                        }
                    }
                    .accessibilityIdentifier("LanguagePicker")
                } footer: {
                    Text(L.t("无论界面选择哪种语言，混合语言识别始终开启。"))
                }
                .listRowBackground(FormSurface())
                .glassStage(0)
                Section(L.t("学期")) {
                    DatePicker(L.t("第 1 周周一"), selection: semesterStart.tactile(), displayedComponents: .date)
                    NavigationLink(L.t("作息时间（每节课的时间）")) {
                        PeriodTableEditor().onAppear { ClassioTouch.action() }.motionDestination("periods", in: motion)
                    }
                    .accessibilityIdentifier("periods")
                    .cardZoomSource("periods", in: motion, radius: 14)
                    Toggle(L.t("课表显示周末"), isOn: $showWeekend)
                }
                .listRowBackground(FormSurface())
                .glassStage(1)

                Section {
                    Stepper(L.t("上课前 {0} 分钟提醒", reminderMinutes), value: $reminderMinutes.tactile(), in: 5...120, step: 5)
                    LabeledContent(L.t("通知权限"), value: notificationStatus)
                    Button {
                        ClassioTouch.action()
                        NotificationScheduler.shared.openNotificationSettings()
                    } label: {
                        SettingsActionLabel(title: L.t("打开通知设置"), symbol: "bell.badge")
                    }
                    Button {
                        ClassioTouch.action()
                        Task {
                            let outcome = await NotificationScheduler.shared.scheduleTestNotification()
                            openSettingsAfterAlert = outcome.shouldOpenSettings
                            permissionAlert = outcome.message
                            await refreshNotificationStatus()
                        }
                    } label: {
                        SettingsActionLabel(title: L.t("发送测试通知（5秒后）"), symbol: "paperplane")
                    }
                    Toggle(L.t("自动开启实时活动"), isOn: $autoLiveActivity)
                    LabeledContent(L.t("实时活动"), value: LiveActivityManager.shared.statusText)
                    Button {
                        ClassioTouch.action()
                        Task {
                            let result = await LiveActivityManager.shared.startNext(courses: DataStore.shared.snapshots())
                            liveActivityAlert = result.message
                        }
                    } label: {
                        SettingsActionLabel(title: L.t("立即开启下一节课实时活动"), symbol: "waveform")
                    }
                } header: {
                    Text(L.t("提醒与实时活动"))
                }
                .listRowBackground(FormSurface())
                .glassStage(2)

                Section {
                    Toggle(L.t("自动归类上课照片"), isOn: $autoClassifyPhotos)
                    Stepper(L.t("前后容差 {0} 分钟", tolerance), value: $tolerance.tactile(), in: 0...30, step: 5)
                    Toggle(L.t("只归类学习资料（板书、PPT 等）"), isOn: $onlyStudyPhotos)
                    Toggle(L.t("同时保存到“文件”App"), isOn: $exportToFiles)
                } header: {
                    Text(L.t("复习资料"))
                } footer: {
                    Text(L.t("首次使用请到「复习资料」选择归类范围并授权。照片会被加入“照片”App 中「专业」文件夹下的「课程 · 复习资料」相簿；副本保存在“文件 > 我的 iPhone > Classio > 复习资料 > 专业 > 课程”。"))
                }
                .listRowBackground(FormSurface())

                Section {
                    Toggle(L.t("使用 Apple 智能"), isOn: $useAI)
                    LabeledContent(L.t("状态"), value: AIScheduleExtractor.availabilityDescription)
                } header: {
                    Text(L.t("Apple 智能"))
                } footer: {
                    Text(L.t("设备支持时，可用 Apple 智能辅助识别课表和整理学习资料。关闭后仍可用本地规则识别课表。"))
                }
                .listRowBackground(FormSurface())

                Section {
                    Button(L.t("清空全部课程"), role: .destructive) { ClassioTouch.action(); confirmClear = true }
                }
                .listRowBackground(FormSurface())

                Section {
                    NavigationLink(L.t("隐私政策")) {
                        ClassioPrivacyView().onAppear { ClassioTouch.action() }.motionDestination("privacy", in: motion)
                    }
                    // The Form owns the rounded row. A second mask here
                    // rounds the tight text bounds and cuts off CJK strokes.
                    .cardZoomSource("privacy", in: motion, radius: 14)
                    Link(L.t("联系技术支持"), destination: URL(string: "mailto:billieuph@gmail.com")!)
                    LabeledContent(L.t("版本"), value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
                }
                .listRowBackground(FormSurface())
            }
            .toggleStyle(SettingsSwitchStyle())
            .glassEntrance()
            .scrollContentBackground(.hidden)
            .containerBackground(.clear, for: .navigation)
            .navigationTitle(L.t("设置"))
            .task(id: scenePhase) {
                if scenePhase == .active { await refreshNotificationStatus() }
            }
            .onChange(of: reminderMinutes) { _, _ in Task { await refresh() } }
            .onChange(of: autoLiveActivity) { _, _ in Task { await refresh() } }
            .onChange(of: semesterStartRaw) { _, _ in Task { await refresh() } }
            .confirmationDialog(L.t("确定清空全部 {0} 门课程？", courses.count), isPresented: $confirmClear, titleVisibility: .visible) {
                Button(L.t("清空"), role: .destructive) {
                    for course in courses { context.delete(course) }
                    do {
                        try context.save()
                        ClassioTouch.action()
                        Task { await refresh() }
                    } catch {
                        context.rollback()
                        saveError = error.localizedDescription
                    }
                }
            }
            .alert(L.t("保存失败"), isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                Button(L.t("好"), role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
            .alert(L.t("通知权限"), isPresented: Binding(get: { permissionAlert != nil }, set: { if !$0 { permissionAlert = nil } })) {
                if openSettingsAfterAlert {
                    Button(L.t("打开本 App 设置页")) {
                        ClassioTouch.action()
                        NotificationScheduler.shared.openAppSettings()
                    }
                    Button(L.t("打开通知设置")) {
                        ClassioTouch.action()
                        NotificationScheduler.shared.openNotificationSettings()
                    }
                    Button(L.t("取消"), role: .cancel) {}
                } else {
                    Button(L.t("好"), role: .cancel) {}
                }
            } message: {
                Text(permissionAlert ?? "")
            }
            .alert(L.t("实时活动"), isPresented: Binding(get: { liveActivityAlert != nil }, set: { if !$0 { liveActivityAlert = nil } })) {
                Button(L.t("好"), role: .cancel) {}
            } message: {
                Text(liveActivityAlert ?? "")
            }
        }
    }

    private func refresh() async {
        await AppCoordinator.shared.refreshAll()
        await refreshNotificationStatus()
    }

    private func refreshNotificationStatus() async {
        notificationStatus = await NotificationScheduler.shared.authorizationStatusText
    }
}

struct PeriodTableEditor: View {
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var slots = SharedSettings.periodSlots
    @State private var durationMinutes = SharedSettings.periodDurationMinutes
    @State private var breakMinutes = SharedSettings.periodBreakMinutes
    @State private var firstStartMinutes: Int = SharedSettings.periodSlots.first?.startMinutes ?? 8 * 60
    @State private var autoCascade = true
    @State private var updateError: String?

    private var nextSlot: PeriodSlot? {
        PeriodTable.nextSlot(after: slots, firstStartMinutes: firstStartMinutes,
                             durationMinutes: durationMinutes, breakMinutes: breakMinutes)
    }

    var body: some View {
        Form {
            Section {
                Stepper(L.t("每节课时长 {0} 分钟", durationMinutes), value: parameter($durationMinutes).tactile(), in: 5...120, step: 5)
                Stepper(L.t("课间休息 {0} 分钟", breakMinutes), value: parameter($breakMinutes).tactile(), in: 0...60, step: 5)
                DatePicker(L.t("第一节上课"), selection: binding(for: parameter($firstStartMinutes)).tactile(), displayedComponents: .hourAndMinute)
                Toggle(L.t("改完后自动重排后面所有节"), isOn: $autoCascade)
                Button { ClassioTouch.action(); applyCascade(updateCourses: true) } label: {
                    SettingsActionLabel(title: L.t("按以上规则重新生成全部作息"), symbol: "arrow.triangle.2.circlepath")
                }
            } header: {
                Text(L.t("批量设置"))
            } footer: {
                Text(L.t("例：第一节 08:50、时长 40、课间 10 → ①08:50–09:30 ②09:40–10:20 ③10:30–11:10 ④11:20–12:00。重排后会同步更新已有课程的上下课时间。"))
            }
            .listRowBackground(FormSurface())
            .glassStage(0)

            if slots.count >= 4 {
                Section(L.t("预览（前 4 节）")) {
                    ForEach(slots.prefix(4)) { slot in
                        LabeledContent(L.t("第 {0} 节", slot.index),
                                       value: "\(TimeFormat.string(slot.startMinutes))–\(TimeFormat.string(slot.endMinutes))")
                    }
                }
            }

            ForEach($slots) { $slot in
                Section(L.t("第 {0} 节 · {1}–{2}", slot.index, TimeFormat.string(slot.startMinutes), TimeFormat.string(slot.endMinutes))) {
                    DatePicker(L.t("上课"), selection: binding(for: $slot.startMinutes).tactile(), displayedComponents: .hourAndMinute)
                    DatePicker(L.t("下课"), selection: binding(for: $slot.endMinutes).tactile(), displayedComponents: .hourAndMinute)
                }
            }
            Section {
                Button(L.t("增加一节")) {
                    guard let nextSlot else { return }
                    ClassioTouch.selection()
                    slots.append(nextSlot)
                }
                .disabled(nextSlot == nil)
                if slots.count > 1 {
                    Button(L.t("删除最后一节"), role: .destructive) { ClassioTouch.selection(); slots.removeLast() }
                }
                Button(L.t("恢复默认")) {
                    ClassioTouch.action()
                    slots = PeriodTable.defaultSlots
                    firstStartMinutes = slots.first?.startMinutes ?? 8 * 60
                    durationMinutes = 45
                    breakMinutes = 10
                    SharedSettings.periodDurationMinutes = durationMinutes
                    SharedSettings.periodBreakMinutes = breakMinutes
                }
            } footer: {
                if nextSlot == nil {
                    Text(L.t("当天剩余时间不足，请先调整最后一节的下课时间或课间时长。"))
                }
            }
            .listRowBackground(FormSurface())
            .glassStage(1)
            Section {
                Button { ClassioTouch.action(); applyToCourses() } label: {
                    SettingsActionLabel(title: L.t("按新作息更新所有课程时间"), symbol: "clock.arrow.2.circlepath")
                }
            } footer: {
                Text(L.t("根据每门课的节次重新计算上下课时间。"))
            }
            .listRowBackground(FormSurface())
            .glassStage(2)
        }
        .glassEntrance()
        .scrollContentBackground(.hidden)
        .background(GlassBackground())
        .animation(reduce ? .easeOut(duration: 0.14) : .smooth(duration: 0.3), value: slots.count)
        .navigationTitle(L.t("作息时间"))
        .onChange(of: slots) { _, newValue in
            guard SharedSettings.periodSlots != newValue else { return }
            SharedSettings.periodSlots = newValue
            Task { await AppCoordinator.shared.refreshAll() }
        }
        .alert(L.t("保存失败"), isPresented: Binding(get: { updateError != nil }, set: { if !$0 { updateError = nil } })) {
            Button(L.t("好"), role: .cancel) {}
        } message: {
            Text(updateError ?? "")
        }
    }

    // Only edits to the three rule controls should cascade. Restoring the
    // default table (including lunch) and opening this page are not edits.
    private func parameter(_ value: Binding<Int>) -> Binding<Int> {
        Binding(get: { value.wrappedValue }, set: { updated in
            guard updated != value.wrappedValue else { return }
            value.wrappedValue = updated
            SharedSettings.periodDurationMinutes = durationMinutes
            SharedSettings.periodBreakMinutes = breakMinutes
            if autoCascade { applyCascade(updateCourses: true) }
        })
    }

    private func applyCascade(updateCourses: Bool) {
        let count = max(slots.count, 1)
        slots = PeriodTable.cascade(count: count,
                                    firstStartMinutes: firstStartMinutes,
                                    durationMinutes: durationMinutes,
                                    breakMinutes: breakMinutes)
        SharedSettings.periodDurationMinutes = durationMinutes
        SharedSettings.periodBreakMinutes = breakMinutes
        SharedSettings.periodSlots = slots
        if updateCourses { applyToCourses() }
        else { Task { await AppCoordinator.shared.refreshAll() } }
    }

    private func applyToCourses() {
        for course in DataStore.shared.courses() {
            guard let time = PeriodTable.interval(from: course.startPeriod, through: course.endPeriod, in: slots)
            else { continue }
            course.startMinutes = time.start
            course.endMinutes = time.end
        }
        let context = DataStore.shared.context
        do {
            try context.save()
            Task { await AppCoordinator.shared.refreshAll() }
        } catch {
            context.rollback()
            updateError = error.localizedDescription
        }
    }

    private func binding(for minutes: Binding<Int>) -> Binding<Date> {
        Binding(
            get: { SemesterCalendar.date(on: .now, minutes: minutes.wrappedValue) },
            set: {
                let c = SemesterCalendar.calendar.dateComponents([.hour, .minute], from: $0)
                minutes.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            }
        )
    }
}

private struct SettingsActionLabel: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .frame(width: 34, height: 34)
                .glassEffect(.regular.tint(.accentColor.opacity(0.12)).interactive(), in: .circle)
                .accessibilityHidden(true)
            Text(title).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(.rect)
    }
}

private struct ThemeLink: View {
    let space: Namespace.ID
    @Environment(\.colorScheme) private var scheme
    @AppStorage(BackgroundTheme.key) private var theme = BackgroundTheme.aurora
    @AppStorage(BackgroundTheme.tintKey) private var tint = "7295ED"

    var body: some View {
        NavigationLink {
            ThemePicker().onAppear { ClassioTouch.action() }.motionDestination("theme", in: space)
        } label: {
            HStack(spacing: 12) {
                Circle().fill(LinearGradient(colors: theme.palette(dark: scheme == .dark, tint: tint),
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(Circle().stroke(.primary.opacity(0.12)))
                    .frame(width: 30, height: 30)
                Text(L.t("背景配色"))
                Spacer()
                Text(theme.title).foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("themePicker")
        .cardZoomSource("theme", in: space, radius: 14)
    }
}

private struct ThemePicker: View {
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var type
    @AppStorage(BackgroundTheme.key) private var theme = BackgroundTheme.aurora
    @AppStorage(BackgroundTheme.tintKey) private var tint = "7295ED"
    @Namespace private var selection

    private var color: Binding<Color> {
        Binding(get: { Color(hex: tint) }, set: { value in
            tint = value.hexString
            theme = .custom
        })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14),
                                         count: type.isAccessibilitySize ? 1 : 2), spacing: 16) {
                    ForEach(BackgroundTheme.allCases.filter { $0 != .custom }) { item in
                        Button { if theme != item { ClassioTouch.selection(); theme = item } } label: {
                            VStack(alignment: .leading, spacing: 10) {
                                swatch(item)
                                Text(item.title).font(.subheadline.weight(.medium)).padding(.horizontal, 6)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(CardPress())
                        .accessibilityIdentifier("theme." + item.id)
                        .accessibilityAddTraits(theme == item ? .isSelected : [])
                    }
                }
                .glassStage(0)
                HStack(spacing: 16) {
                    Button { if theme != .custom { ClassioTouch.selection(); theme = .custom } } label: {
                        HStack(spacing: 10) {
                            swatch(.custom, height: 46).frame(width: 54)
                            Text(BackgroundTheme.custom.title)
                        }
                    }
                    .buttonStyle(CardPress())
                    .accessibilityIdentifier("theme.custom")
                    .accessibilityAddTraits(theme == .custom ? .isSelected : [])
                    Spacer()
                    ColorPicker(BackgroundTheme.custom.title, selection: color, supportsOpacity: false)
                        .labelsHidden()
                }
                .padding(14)
                .glassEffect(.regular, in: .rect(cornerRadius: 24))
                .glassStage(1)
                Text(L.t("背景会跟随系统切换浅色和深色，课程颜色保持不变。"))
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 6)
            }
            .glassEntrance()
            .padding(20)
            .animation(reduce ? .easeOut(duration: 0.15) : .snappy(duration: 0.34), value: theme)
        }
        .navigationTitle(L.t("背景配色"))
        .background(GlassBackground())
    }

    private func swatch(_ item: BackgroundTheme, height: CGFloat = 100) -> some View {
        let colors = item.palette(dark: scheme == .dark, tint: tint)
        let shape = RoundedRectangle(cornerRadius: height > 60 ? 22 : 14)
        return MeshGradient(width: 3, height: 3, points: [
            SIMD2<Float>(0,0), SIMD2(0.5,0), SIMD2(1,0),
            SIMD2(0,0.5), SIMD2(0.65,0.62), SIMD2(1,0.5),
            SIMD2(0,1), SIMD2(0.5,1), SIMD2(1,1)
        ], colors: colors)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.12)))
        .overlay(alignment: .bottomTrailing) {
            if theme == item {
                Image(systemName: "checkmark")
                    .font(.caption.bold())
                    .frame(width: 26, height: 26)
                    .glassEffect(.regular, in: .circle)
                    .padding(8)
                    .transition(reduce ? .opacity : .scale(scale: 0.76).combined(with: .opacity))
            }
        }
        .overlay {
            if theme == item {
                if reduce {
                    shape.strokeBorder(.primary, lineWidth: 2)
                } else {
                    shape.strokeBorder(.primary, lineWidth: 2)
                        .matchedGeometryEffect(id: "outline", in: selection)
                }
            }
        }
    }
}

// A short tap immediately after scrolling can finish before the native
// switch sends valueChanged. Both paths request the same destination, so
// a tap that reaches both changes the value once. Drags stay native.
private struct SettingsSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        let switchValue = configuration.$isOn.tactile()
        return Toggle(isOn: switchValue) { configuration.label }
            .toggleStyle(.switch)
            .gesture(SettingsTap(value: switchValue))
    }
}

// Observe a completed tap without delaying or cancelling the switch's
// own tracking. A swipe, a scroll or a cancelled press is not a tap.
private struct SettingsTap: UIGestureRecognizerRepresentable {
    let value: Binding<Bool>

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    // On iOS 26, a drag from one end of a switch to the other can still
    // qualify as a tap. Measure travel in the window, not the moving thumb.
    final class ShortTap: UITapGestureRecognizer {
        var source: Binding<Bool>?
        private(set) var target = false
        private var origin = CGPoint.zero
        private var start: TimeInterval = 0

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let finger = touches.first, let source else { state = .failed; return }
            // A second press may arrive before SwiftUI draws the first change.
            target = !source.wrappedValue
            origin = finger.location(in: nil)
            start = finger.timestamp
            super.touchesBegan(touches, with: event)
        }

        private func stationary(_ touches: Set<UITouch>) -> Bool {
            guard let finger = touches.first else { return false }
            let point = finger.location(in: nil)
            return finger.timestamp - start < 0.25 && hypot(point.x - origin.x, point.y - origin.y) < 10
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard stationary(touches) else { state = .failed; return }
            super.touchesMoved(touches, with: event)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            guard stationary(touches) else { state = .failed; return }
            super.touchesEnded(touches, with: event)
        }
    }

    func makeUIGestureRecognizer(context: Context) -> ShortTap {
        let tap = ShortTap()
        tap.source = value
        tap.delegate = context.coordinator
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        return tap
    }

    func updateUIGestureRecognizer(_ recognizer: ShortTap, context: Context) {
        recognizer.source = value
    }

    func handleUIGestureRecognizerAction(_ recognizer: ShortTap, context: Context) {
        if recognizer.state == .ended, value.wrappedValue != recognizer.target {
            value.wrappedValue = recognizer.target
        }
    }
}
