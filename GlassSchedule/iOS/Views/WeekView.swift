import SwiftData
import SwiftUI

struct WeekView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo:.caption2) private var textScale: CGFloat = 1
    @Query private var records: [Course]
    // A save can move a class out of this week, remove a weekend column or
    // change the time scale. Keep the same live SwiftUI source until UIKit
    // finishes the return zoom, even if SwiftData has deleted the record.
    @State private var origin: (week: Int, courses: [CourseSnapshot])?
    @AppStorage(SharedSettings.Key.semesterStart, store: SharedSettings.defaults) private var semesterStartRaw: Double = 0
    @AppStorage(SharedSettings.Key.showWeekend, store: SharedSettings.defaults) private var showWeekend = false
    @AppStorage(SharedSettings.Key.periodSlots, store: SharedSettings.defaults) private var savedSlots: Data?
    @Environment(\.scenePhase) private var scenePhase
    @State private var today = Date.now
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var week: Int?
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Namespace private var motion
    @State private var toolbarZoom = ToolbarZoom()
    @State private var editor: Editor?

    private enum Source: Hashable {
        case add, course(UUID, Int)
    }

    private struct Editor: Identifiable {
        let id: Source
        var course: Course?
    }

    @State private var feedback = AdditionFeedback()
    @State private var forward = true

    private func present(_ course: CourseSnapshot? = nil) {
        guard editor == nil, origin == nil else { return }
        if let course {
            guard let record = records.first(where: { $0.id == course.id }) else { return }
            let page = displayedWeek
            origin = (page, records.map(\.snapshot))
            editor = Editor(id: .course(course.id, page), course: record)
        } else {
            editor = Editor(id: .add)
        }
        ClassioTouch.action()
    }

    private func releaseOrigin() {
        guard origin != nil else { return }
        withAnimation(reduce ? nil : .smooth(duration: 0.2)) { origin = nil }
    }

    private func courseButton<Label: View>(_ course: CourseSnapshot, radius: CGFloat, @ViewBuilder label: () -> Label) -> some View {
        Button { present(course) } label: {
            label().contentShape(.rect(cornerRadius: radius))
        }
        .buttonStyle(CardPress())
        .accessibilityIdentifier("weekCourse")
        .cardZoomSource(Source.course(course.id, displayedWeek), in: motion, radius: radius)
    }

    private func selectWeek(_ value: Int?) {
        let target = value ?? currentWeek
        guard target != displayedWeek else { return }
        ClassioTouch.selection()
        forward = target > displayedWeek
        withAnimation(reduce ? .easeOut(duration: 0.14) : .smooth(duration: 0.35)) {
            week = value == currentWeek ? nil : value
        }
    }

    private var pageTurn: AnyTransition {
        guard !reduce else { return .opacity }
        // A full-width push keeps the two sets of times and titles separate.
        return .asymmetric(insertion: .move(edge: forward ? .trailing : .leading),
                           removal: .move(edge: forward ? .leading : .trailing))
    }

    @State private var gridWidth: CGFloat = 0

    private let headerHeight: CGFloat = 40

    private var semesterStart: Date { Date(timeIntervalSinceReferenceDate: semesterStartRaw) }
    private var currentWeek: Int { max(1, SemesterCalendar.weekNumber(of: today, semesterStart: semesterStart)) }
    private var lastWeek: Int { max(30, currentWeek) }
    private var displayedWeek: Int { origin?.week ?? week ?? currentWeek }
    private var slots: [PeriodSlot] {
        guard let savedSlots, let result = try? JSONDecoder().decode([PeriodSlot].self, from: savedSlots),
              !result.isEmpty else { return PeriodTable.defaultSlots }
        return result
    }
    private func days(for courses: [CourseSnapshot]) -> [Int] {
        let hasWeekendClass = courses.contains { $0.weekday >= 6 }
        return Array(1...((showWeekend || hasWeekendClass) ? 7 : 5))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    weekPicker.glassStage(0)
                    ZStack(alignment: .top) {
                        weekPage(origin?.courses ?? records.map(\.snapshot))
                            .id(displayedWeek)
                            .transition(pageTurn)
                    }
                    .clipped()
                    .glassStage(1)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                        if width > 0 { gridWidth = width }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 20)
            }
            .glassEntrance()
            .containerBackground(.clear, for: .navigation)
            .navigationTitle(L.t("课表"))
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { today = .now }
            }
            .onChange(of: semesterStartRaw) { _, _ in week = nil }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = .now }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    ToolbarGlassButton(zoom: toolbarZoom, symbol: "plus",
                                       title: L.t("添加课程"), identifier: "addCourse") {
                        present()
                    }
                }
                .sharedBackgroundVisibility(.hidden)
            }
            .fullScreenCover(item: $editor, onDismiss: {
                toolbarZoom.restore()
                releaseOrigin()
                feedback.editorDidDismiss()
            }) { target in
                CourseEditorView(course: target.course, feedback: feedback)
                    .background {
                        if !reduce && (target.id == .add || target.course != nil) {
                            ZoomTransition(toolbar: target.id == .add ? toolbarZoom : nil,
                                           onLanding: releaseOrigin)
                                .frame(width: 0, height: 0)
                        }
                    }
                    .motionDestination(target.id, in: motion)
            }
        }
        .toolbarZoomSource(Source.add, rect: toolbarZoom.rect, in: motion)
    }

    private func weekPage(_ courses: [CourseSnapshot]) -> some View {
        let days = days(for: courses)
        return VStack(spacing: 12) {
            if typeSize >= .xxLarge {
                ForEach(days,id:\.self) { day in
                    let daily = courses.filter {
                        $0.weekday == day && $0.occurs(inWeek:displayedWeek)
                    }.sorted { resolvedStart($0) < resolvedStart($1) }
                    VStack(alignment:.leading,spacing:12) {
                        Text(L.day(day) + " · " + dateText(for:day)).font(.headline)
                        if daily.isEmpty { Text("—") }
                        ForEach(daily) { course in
                            courseButton(course, radius: 14) {
                                VStack(alignment:.leading) {
                                    Text(course.name).bold()
                                    Text(course.timeText)
                                    if !course.classroom.isEmpty { Text(course.classroom) }
                                    if !course.teacher.isEmpty { Text(course.teacher) }
                                }
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal:false,vertical:true)
                                .frame(maxWidth:.infinity,alignment:.leading)
                                .padding()
                                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 14))
                            }
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
            } else { grid(courses, days: days) }
        }
    }

    private var weekPicker: some View {
        GlassEffectContainer {
            HStack {
                Button(L.t("上一周"), systemImage: "chevron.left") { selectWeek(max(1, displayedWeek - 1)) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .disabled(displayedWeek <= 1)
                Spacer()
                VStack(spacing: 0) {
                    Text(L.t("第 {0} 周", displayedWeek)).font(.headline)
                        .contentTransition(reduce ? .opacity : .numericText(value: Double(displayedWeek)))
                    if displayedWeek != currentWeek {
                        Button(L.t("回到本周")) { selectWeek(nil) }.font(.caption)
                    } else {
                        Text(L.t("本周")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 5)
                .glassEffect(.regular, in: .capsule)
                Spacer()
                Button(L.t("下一周"), systemImage: "chevron.right") { selectWeek(min(lastWeek, displayedWeek + 1)) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .disabled(displayedWeek >= lastWeek)
            }
        }
    }

    private func grid(_ courses: [CourseSnapshot], days: [Int]) -> some View {
        let width = gridWidth > 0 ? gridWidth : 360
        let metrics = GridMetrics(width: width, dayCount: days.count, sizeClass: horizontalSizeClass)
        // Compute the time bounds once for all rows and cards in this layout.
        let periods = WeekGridRow.rows(for: courses, slots: slots)
        let startMinute = min(periods.map(\.startMinutes).min() ?? 480, courses.map(\.startMinutes).min() ?? 1440)
        let endMinute = max(periods.map(\.endMinutes).max() ?? 1320, courses.map(\.endMinutes).max() ?? 0)
        let timelineHeight = CGFloat(max(60, endMinute - startMinute)) * metrics.pointsPerMinute
        let columns = days

        return ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                Color.clear.frame(width: metrics.periodColumnWidth, height: headerHeight)
                ForEach(days, id: \.self) { day in
                    VStack(spacing: 0) {
                        Text(metrics.compactHeaders ? L.shortDay(day) : L.day(day))
                            .font(.caption.bold())
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Text(dateText(for: day))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(width: metrics.columnWidth, height: headerHeight)
                    .background(isToday(day) ? Color.accentColor.opacity(0.15) : .clear, in: .rect(cornerRadius: 8))
                }
            }

            ForEach(periods) { slot in
                let top = CGFloat(slot.startMinutes - startMinute) * metrics.pointsPerMinute
                let height = max(26, CGFloat(max(1, slot.endMinutes - slot.startMinutes)) * metrics.pointsPerMinute)
                HStack(spacing: 0) {
                    VStack(spacing: 1) {
                        if slot.first > 0 {
                            Text(slot.label).font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.65)
                        }
                        Text(TimeFormat.string(slot.startMinutes))
                            .font(.system(size: metrics.timeFontSize * textScale))
                            .foregroundStyle(.secondary)
                        if slot.first > 0 {
                            Text(TimeFormat.string(slot.endMinutes))
                                .font(.system(size: metrics.timeFontSize * textScale))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .frame(width: metrics.periodColumnWidth, height: height, alignment: .top)
                    .padding(.top, 2)

                    RoundedRectangle(cornerRadius: 6)
                        .fill(.quaternary.opacity(0.22))
                        .frame(height: height)
                        .padding(.trailing, 2)
                }
                .offset(y: headerHeight + top)
            }

            ForEach(courses.filter { $0.occurs(inWeek: displayedWeek) && columns.contains($0.weekday) }) { course in
                let column = CGFloat(columns.firstIndex(of: course.weekday) ?? 0)
                let start = resolvedStart(course)
                let end = resolvedEnd(course)
                let top = CGFloat(start - startMinute) * metrics.pointsPerMinute
                let height = max(26, CGFloat(max(1, end - start)) * metrics.pointsPerMinute - 3)
                courseButton(course, radius: 10) {
                    Color.clear
                        .frame(width: max(28, metrics.columnWidth - 4), height: height)
                        .glassEffect(.regular.tint(Color(hex: course.colorHex).opacity(0.55)).interactive(),
                                     in: .rect(cornerRadius: 10))
                        .overlay {
                            CourseBlock(course: course, compact: metrics.compactHeaders)
                        }
                }
                .offset(x: metrics.periodColumnWidth + column * metrics.columnWidth + 2,
                        y: headerHeight + top + 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: headerHeight + timelineHeight + 8, alignment: .topLeading)
    }

    private func resolvedStart(_ course: CourseSnapshot) -> Int {
        if course.endMinutes > course.startMinutes { return course.startMinutes }
        return PeriodTable.slot(course.startPeriod, in: slots)?.startMinutes ?? course.startMinutes
    }

    private func resolvedEnd(_ course: CourseSnapshot) -> Int {
        if course.endMinutes > course.startMinutes { return course.endMinutes }
        return PeriodTable.slot(course.endPeriod, in: slots)?.endMinutes ?? course.startMinutes + 1
    }

    private func date(for day: Int) -> Date {
        let cal = SemesterCalendar.calendar
        let firstMonday = cal.dateInterval(of: .weekOfYear, for: semesterStart)?.start ?? semesterStart
        return cal.date(byAdding: .day, value: (displayedWeek - 1) * 7 + day - 1, to: firstMonday) ?? .now
    }

    private func dateText(for day: Int) -> String {
        date(for: day).formatted(.dateTime.month(.defaultDigits).day())
    }

    private func isToday(_ day: Int) -> Bool {
        SemesterCalendar.calendar.isDateInToday(date(for: day))
    }
}

/// 课表网格度量：按可用宽度调整节次列与纵向密度，不整体等比缩放 UI。
private struct GridMetrics {
    let periodColumnWidth: CGFloat
    let columnWidth: CGFloat
    let pointsPerMinute: CGFloat
    let compactHeaders: Bool
    let timeFontSize: CGFloat

    init(width: CGFloat, dayCount: Int, sizeClass: UserInterfaceSizeClass?) {
        let days = max(dayCount, 1)
        let compact = width < 380 || days >= 7
        compactHeaders = compact
        periodColumnWidth = compact ? 36 : (width < 420 ? 40 : 44)
        columnWidth = max(28, (width - periodColumnWidth) / CGFloat(days))
        // 窄屏略减纵向密度，保证一屏能看到更多节次，但仍保持「分钟轴」语义
        if compact {
            pointsPerMinute = 1.0
            timeFontSize = 7
        } else if sizeClass == .regular {
            pointsPerMinute = 1.35
            timeFontSize = 9
        } else {
            pointsPerMinute = 1.2
            timeFontSize = 8
        }
    }
}

private struct CourseBlock: View {
    @ScaledMetric(relativeTo:.caption2) private var textScale: CGFloat = 1
    let course: CourseSnapshot
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 1 : 2) {
            Text(course.name)
                .font(compact ? .caption2.bold().width(.condensed) : .caption.bold())
                .allowsTightening(true)
                .lineLimit(compact ? 2 : 3)
                .minimumScaleFactor(0.65)
            if !course.classroom.isEmpty {
                Text("@" + course.classroom)
                    .font(.system(size: (compact ? 8 : 10) * textScale))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(.secondary)
            }
            if !compact || course.endMinutes - course.startMinutes >= 70 {
                Text(course.timeText)
                    .font(.system(size: (compact ? 8 : 9) * textScale))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(compact ? 3 : 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

#if DEBUG
#Preview(L.t("课表 · SE")) {
    WeekView()
        .modelContainer(for: Course.self, inMemory: true)
}
#Preview(L.t("课表 · Pro Max"), traits: .fixedLayout(width: 430, height: 932)) {
    WeekView()
        .modelContainer(for: Course.self, inMemory: true)
}
#endif
