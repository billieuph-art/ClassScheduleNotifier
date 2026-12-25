import SwiftData
import SwiftUI

struct SettingsView: View {
    @Namespace private var motion
    @AppStorage(L.key) private var language = ""
    @Environment(\.modelContext) private var context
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

    private var semesterStart: Binding<Date> {
        Binding(get: { Date(timeIntervalSinceReferenceDate: semesterStartRaw) },
                set: { semesterStartRaw = $0.timeIntervalSinceReferenceDate })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ThemeLink(space: motion)
                    Picker(L.t("语言"), selection:$language) {
                        Text(L.t("跟随系统")).tag("")
                        ForEach(L.languages.indices, id:\.self) { index in
                            Text(verbatim:L.names[index]).tag(L.languages[index])
                        }
                    }
                    .accessibilityIdentifier("LanguagePicker")
                } footer: {
                    Text(L.t("无论界面选择哪种语言，混合语言识别始终开启。"))
                }
                Section(L.t("学期")) {
                    DatePicker(L.t("第 1 周周一"), selection: semesterStart, displayedComponents: .date)
                    NavigationLink(L.t("作息时间（每节课的时间）")) {
                        PeriodTableEditor().motionDestination("periods", in: motion)
                    }
                    .accessibilityIdentifier("periods")
                    .motionSource("periods", in: motion, radius: 14)
                    Toggle(L.t("课表显示周末"), isOn: $showWeekend)
                }

                Section {
                    Stepper(L.t("上课前 {0} 分钟提醒", reminderMinutes), value: $reminderMinutes, in: 5...120, step: 5)
                    LabeledContent(L.t("通知权限"), value: notificationStatus)
                    Button(L.t("打开通知设置")) {
                        NotificationScheduler.shared.openNotificationSettings()
                    }
                    Button(L.t("发送测试通知（5秒后）")) {
                        Task {
                            permissionAlert = await NotificationScheduler.shared.scheduleTestNotification()
                            openSettingsAfterAlert = permissionAlert?.contains(L.t("系统设置")) == true
                                || permissionAlert?.contains(L.t("没有通知权限")) == true
                        }
                    }
                    Toggle(L.t("自动开启实时活动"), isOn: $autoLiveActivity)
                    LabeledContent(L.t("实时活动"), value: LiveActivityManager.shared.statusText)
                    Button(L.t("立即开启下一节课实时活动")) {
                        Task {
                            let result = await LiveActivityManager.shared.startNext(courses: DataStore.shared.snapshots())
                            liveActivityAlert = result.message
                        }
                    }
                } header: {
                    Text(L.t("提醒与实时活动"))
                }

                Section {
                    Toggle(L.t("自动归类上课照片"), isOn: $autoClassifyPhotos)
                    Stepper(L.t("前后容差 {0} 分钟", tolerance), value: $tolerance, in: 0...30, step: 5)
                    Toggle(L.t("只归类学习资料（板书、PPT 等）"), isOn: $onlyStudyPhotos)
                    Toggle(L.t("同时保存到“文件”App"), isOn: $exportToFiles)
                } header: {
                    Text(L.t("复习资料"))
                } footer: {
                    Text(L.t("首次使用请到「复习资料」选择归类范围并授权。照片会被加入“照片”App 中「专业」文件夹下的「课程 · 复习资料」相簿；副本保存在“文件 > 我的 iPhone > Classio > 复习资料 > 专业 > 课程”。"))
                }

                Section {
                    Toggle(L.t("使用 Apple 智能"), isOn: $useAI)
                    LabeledContent(L.t("状态"), value: AIScheduleExtractor.availabilityDescription)
                } header: {
                    Text(L.t("Apple 智能"))
                } footer: {
                    Text(L.t("设备支持时，可用 Apple 智能辅助识别课表和整理学习资料。关闭后仍可用本地规则识别课表。"))
                }

                Section {
                    Button(L.t("清空全部课程"), role: .destructive) { confirmClear = true }
                }

                Section {
                    NavigationLink(L.t("隐私政策")) {
                        ClassioPrivacyView().motionDestination("privacy", in: motion)
                    }
                    .motionSource("privacy", in: motion, radius: 14)
                    Link(L.t("联系技术支持"), destination: URL(string: "mailto:billieuph@gmail.com")!)
                    LabeledContent(L.t("版本"), value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
                }
            }
            .scrollContentBackground(.hidden)
            .background(GlassBackground())
            .navigationTitle(L.t("设置"))
            .task { await refreshNotificationStatus() }
            .onChange(of: reminderMinutes) { _, _ in Task { await refresh() } }
            .onChange(of: semesterStartRaw) { _, _ in Task { await refresh() } }
            .confirmationDialog(L.t("确定清空全部 {0} 门课程？", courses.count), isPresented: $confirmClear, titleVisibility: .visible) {
                Button(L.t("清空"), role: .destructive) {
                    for course in courses { context.delete(course) }
                    try? context.save()
                    Task { await refresh() }
                }
            }
            .alert(L.t("通知权限"), isPresented: Binding(get: { permissionAlert != nil }, set: { if !$0 { permissionAlert = nil } })) {
                if openSettingsAfterAlert {
                    Button(L.t("打开本 App 设置页")) { NotificationScheduler.shared.openAppSettings() }
                    Button(L.t("打开通知设置")) { NotificationScheduler.shared.openNotificationSettings() }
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

    private func handleNotificationPermission() async {
        let outcome = await NotificationScheduler.shared.ensurePermission()
        openSettingsAfterAlert = outcome.shouldOpenSettings
        permissionAlert = outcome.message
        await refreshNotificationStatus()
        if outcome == .granted || outcome == .provisional {
            await AppCoordinator.shared.refreshAll()
        } else if outcome.shouldOpenSettings {
            try? await Task.sleep(for: .milliseconds(400))
            NotificationScheduler.shared.openAppSettings()
        }
    }
}

struct PeriodTableEditor: View {
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var slots = SharedSettings.periodSlots
    @State private var durationMinutes = SharedSettings.periodDurationMinutes
    @State private var breakMinutes = SharedSettings.periodBreakMinutes
    @State private var firstStartMinutes: Int = SharedSettings.periodSlots.first?.startMinutes ?? 8 * 60
    @State private var autoCascade = true
    @State private var suppressCascade = false

    private var nextSlot: PeriodSlot? {
        PeriodTable.nextSlot(after: slots, firstStartMinutes: firstStartMinutes,
                             durationMinutes: durationMinutes, breakMinutes: breakMinutes)
    }

    var body: some View {
        Form {
            Section {
                Stepper(L.t("每节课时长 {0} 分钟", durationMinutes), value: $durationMinutes, in: 5...120, step: 5)
                Stepper(L.t("课间休息 {0} 分钟", breakMinutes), value: $breakMinutes, in: 0...60, step: 5)
                DatePicker(L.t("第一节上课"), selection: binding(for: $firstStartMinutes), displayedComponents: .hourAndMinute)
                Toggle(L.t("改完后自动重排后面所有节"), isOn: $autoCascade)
                Button(L.t("按以上规则重新生成全部作息")) { applyCascade(updateCourses: true) }
            } header: {
                Text(L.t("批量设置"))
            } footer: {
                Text(L.t("例：第一节 08:50、时长 40、课间 10 → ①08:50–09:30 ②09:40–10:20 ③10:30–11:10 ④11:20–12:00。重排后会同步更新已有课程的上下课时间。"))
            }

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
                    DatePicker(L.t("上课"), selection: binding(for: $slot.startMinutes), displayedComponents: .hourAndMinute)
                    DatePicker(L.t("下课"), selection: binding(for: $slot.endMinutes), displayedComponents: .hourAndMinute)
                }
            }
            Section {
                Button(L.t("增加一节")) {
                    guard let nextSlot else { return }
                    slots.append(nextSlot)
                }
                .disabled(nextSlot == nil)
                if slots.count > 1 {
                    Button(L.t("删除最后一节"), role: .destructive) { slots.removeLast() }
                }
                Button(L.t("恢复默认")) {
                    suppressCascade = true
                    slots = PeriodTable.defaultSlots
                    firstStartMinutes = slots.first?.startMinutes ?? 8 * 60
                    durationMinutes = 45
                    breakMinutes = 10
                    suppressCascade = false
                }
            } footer: {
                if nextSlot == nil {
                    Text(L.t("当天剩余时间不足，请先调整最后一节的下课时间或课间时长。"))
                }
            }
            Section {
                Button(L.t("按新作息更新所有课程时间")) { applyToCourses() }
            } footer: {
                Text(L.t("根据每门课的节次重新计算上下课时间。"))
            }
        }
        .scrollContentBackground(.hidden)
        .background(GlassBackground())
        .animation(reduce ? .easeOut(duration: 0.14) : .smooth(duration: 0.3), value: slots.count)
        .navigationTitle(L.t("作息时间"))
        .onChange(of: durationMinutes) { _, newValue in
            SharedSettings.periodDurationMinutes = newValue
            if autoCascade { applyCascade(updateCourses: true) }
        }
        .onChange(of: breakMinutes) { _, newValue in
            SharedSettings.periodBreakMinutes = newValue
            if autoCascade { applyCascade(updateCourses: true) }
        }
        .onChange(of: firstStartMinutes) { _, _ in
            if autoCascade { applyCascade(updateCourses: true) }
        }
        .onChange(of: slots) { _, newValue in
            guard !suppressCascade else { return }
            SharedSettings.periodSlots = newValue
            Task { await AppCoordinator.shared.refreshAll() }
        }
        .onAppear {
            // 若当前作息把课间算进了课时（如下课时间=下一节上课），按批量参数纠正一次
            if slotsLookMergedWithBreak() {
                applyCascade(updateCourses: true)
            }
        }
    }

    /// 检测「08:50–09:40、09:40–10:30」这种把课间吃进课时的错误作息。
    private func slotsLookMergedWithBreak() -> Bool {
        guard slots.count >= 2, breakMinutes > 0 else { return false }
        var suspicious = 0
        for index in 0..<(slots.count - 1) {
            let current = slots[index]
            let next = slots[index + 1]
            let duration = current.endMinutes - current.startMinutes
            if current.endMinutes == next.startMinutes, duration == durationMinutes + breakMinutes {
                suspicious += 1
            }
        }
        return suspicious >= 2
    }

    private func applyCascade(updateCourses: Bool) {
        suppressCascade = true
        let count = max(slots.count, 1)
        slots = PeriodTable.cascade(count: count,
                                    firstStartMinutes: firstStartMinutes,
                                    durationMinutes: durationMinutes,
                                    breakMinutes: breakMinutes)
        SharedSettings.periodDurationMinutes = durationMinutes
        SharedSettings.periodBreakMinutes = breakMinutes
        SharedSettings.periodSlots = slots
        suppressCascade = false
        if updateCourses { applyToCourses() }
        else { Task { await AppCoordinator.shared.refreshAll() } }
    }

    private func applyToCourses() {
        for course in DataStore.shared.courses() {
            if let s = PeriodTable.slot(course.startPeriod, in: slots) { course.startMinutes = s.startMinutes }
            if let e = PeriodTable.slot(course.endPeriod, in: slots) { course.endMinutes = e.endMinutes }
        }
        DataStore.shared.save()
        Task { await AppCoordinator.shared.refreshAll() }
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

private struct ThemeLink: View {
    let space: Namespace.ID
    @Environment(\.colorScheme) private var scheme
    @AppStorage(BackgroundTheme.key) private var theme = BackgroundTheme.aurora
    @AppStorage(BackgroundTheme.tintKey) private var tint = "7295ED"

    var body: some View {
        NavigationLink {
            ThemePicker().motionDestination("theme", in: space)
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
        .motionSource("theme", in: space, radius: 16)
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
                        Button { theme = item } label: {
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
                HStack(spacing: 16) {
                    Button { theme = .custom } label: {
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
                Text(L.t("背景会跟随系统切换浅色和深色，课程颜色保持不变。"))
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 6)
            }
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
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2).symbolRenderingMode(.palette)
                    .foregroundStyle(.background, .primary)
                    .padding(10)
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
