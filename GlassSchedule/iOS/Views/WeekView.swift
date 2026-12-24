import SwiftData
import SwiftUI

struct WeekView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo:.caption2) private var textScale: CGFloat = 1
    @Query private var courses: [Course]
    @AppStorage(SharedSettings.Key.semesterStart, store: SharedSettings.defaults) private var semesterStartRaw: Double = 0
    @AppStorage(SharedSettings.Key.showWeekend, store: SharedSettings.defaults) private var showWeekend = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var week: Int?
    @Namespace private var motion
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.layoutDirection) private var direction
    @State private var editor: Editor?
    @State private var forward = true

    private enum Source: Hashable {
        case add
        case course(UUID, Int)
    }

    private struct Editor: Identifiable {
        let id: Source
        let course: Course?
    }

    private func edit(_ course: Course) {
        editor = Editor(id: .course(course.id, displayedWeek), course: course)
    }

    private func selectWeek(_ value: Int?) {
        let target = value ?? currentWeek
        guard target != displayedWeek else { return }
        forward = target > displayedWeek
        withAnimation(reduce ? .easeOut(duration: 0.14) : .smooth(duration: 0.35)) {
            week = value
        }
    }

    private var pageTurn: AnyTransition {
        guard !reduce else { return .opacity }
        let dx: CGFloat = forward == (direction == .leftToRight) ? 46 : -46
        return .asymmetric(insertion: .offset(x: dx).combined(with: .opacity),
                           removal: .offset(x: -dx).combined(with: .opacity))
    }

    @State private var gridWidth: CGFloat = 0

    private let headerHeight: CGFloat = 40

    private var semesterStart: Date { Date(timeIntervalSinceReferenceDate: semesterStartRaw) }
    private var currentWeek: Int { max(1, SemesterCalendar.weekNumber(of: .now, semesterStart: semesterStart)) }
    private var displayedWeek: Int { week ?? currentWeek }
    private var slots: [PeriodSlot] { SharedSettings.periodSlots }
    private var days: [Int] {
        let hasWeekendClass = courses.contains { $0.weekday >= 6 }
        return Array(1...((showWeekend || hasWeekendClass) ? 7 : 5))
    }

    private var timelineStart: Int {
        min(slots.map(\.startMinutes).min() ?? 8 * 60, courses.map(\.startMinutes).min() ?? 24 * 60)
    }
    private var timelineEnd: Int {
        max(timelineStart + 60, slots.map(\.endMinutes).max() ?? 22 * 60, courses.map(\.endMinutes).max() ?? 0)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    weekPicker
                    weekPage
                        .id(displayedWeek)
                        .transition(pageTurn)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 20)
            }
            .background(GlassBackground())
            .navigationTitle(L.t("课表"))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L.t("添加课程"), systemImage: "plus") {
                        editor = Editor(id: .add, course: nil)
                    }
                    .accessibilityIdentifier("addCourse")
                    .motionSource(Source.add, in: motion, radius: 24)
                }
            }
            .fullScreenCover(item: $editor) { target in
                CourseEditorView(course: target.course)
                    .motionDestination(target.id, in: motion)
            }
        }
    }

    @ViewBuilder private var weekPage: some View {
        VStack(spacing: 12) {
            if typeSize >= .xxLarge {
                ForEach(days,id:\.self) { day in
                    let daily = courses.filter {
                        $0.weekday == day && $0.snapshot.occurs(inWeek:displayedWeek)
                    }.sorted { resolvedStart($0) < resolvedStart($1) }
                    VStack(alignment:.leading,spacing:12) {
                        Text(L.day(day) + " · " + dateText(for:day)).font(.headline)
                        if daily.isEmpty { Text("—") }
                        ForEach(daily) { course in
                            Button { edit(course) } label: {
                                VStack(alignment:.leading) {
                                    Text(course.name).bold()
                                    Text(course.snapshot.timeText)
                                    if !course.classroom.isEmpty { Text(course.classroom) }
                                    if !course.teacher.isEmpty { Text(course.teacher) }
                                }
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal:false,vertical:true)
                                .frame(maxWidth:.infinity,alignment:.leading)
                                .padding()
                                .background(.thinMaterial,in:.rect(cornerRadius:14))
                            }
                            .buttonStyle(CardPress())
                            .motionSource(Source.course(course.id, displayedWeek), in: motion, radius: 14)
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
            } else { grid }
        }
    }

    private var weekPicker: some View {
        GlassEffectContainer {
            HStack {
                Button(L.t("上一周"), systemImage: "chevron.left") { selectWeek(max(1, displayedWeek - 1)) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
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
                Spacer()
                Button(L.t("下一周"), systemImage: "chevron.right") { selectWeek(min(30, displayedWeek + 1)) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
            }
        }
    }

    private var grid: some View {
        let width = gridWidth > 0 ? gridWidth : 360
        let metrics = GridMetrics(width: width, dayCount: days.count, sizeClass: horizontalSizeClass)
        let timelineHeight = CGFloat(max(60, timelineEnd - timelineStart)) * metrics.pointsPerMinute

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

            ForEach(slots) { slot in
                let top = yOffset(for: slot.startMinutes, ppm: metrics.pointsPerMinute)
                let height = max(26, CGFloat(max(1, slot.endMinutes - slot.startMinutes)) * metrics.pointsPerMinute)
                HStack(spacing: 0) {
                    VStack(spacing: 1) {
                        Text("\(slot.index)").font(.caption.bold())
                        Text(TimeFormat.string(slot.startMinutes))
                            .font(.system(size: metrics.timeFontSize * textScale))
                            .foregroundStyle(.secondary)
                        Text(TimeFormat.string(slot.endMinutes))
                            .font(.system(size: metrics.timeFontSize * textScale))
                            .foregroundStyle(.tertiary)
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

            ForEach(courses.filter { $0.snapshot.occurs(inWeek: displayedWeek) && days.contains($0.weekday) }) { course in
                let column = CGFloat(days.firstIndex(of: course.weekday) ?? 0)
                let start = resolvedStart(course)
                let end = resolvedEnd(course)
                let top = yOffset(for: start, ppm: metrics.pointsPerMinute)
                let height = max(26, CGFloat(max(1, end - start)) * metrics.pointsPerMinute - 3)
                Button { edit(course) } label: {
                    CourseBlock(course: course, compact: metrics.compactHeaders)
                        .frame(width: max(28, metrics.columnWidth - 4), height: height)
                        .contentShape(.rect(cornerRadius: 10))
                }
                .buttonStyle(CardPress())
                .accessibilityIdentifier("weekCourse")
                .motionSource(Source.course(course.id, displayedWeek), in: motion, radius: 10)
                .offset(x: metrics.periodColumnWidth + column * metrics.columnWidth + 2,
                        y: headerHeight + top + 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: headerHeight + timelineHeight + 8, alignment: .topLeading)
        .background {
            GeometryReader { geo in
                Color.clear.preference(key: WeekGridWidthKey.self, value: geo.size.width)
            }
        }
        .onPreferenceChange(WeekGridWidthKey.self) { gridWidth = $0 }
    }

    private func yOffset(for minutes: Int, ppm: CGFloat) -> CGFloat {
        CGFloat(minutes - timelineStart) * ppm
    }

    private func resolvedStart(_ course: Course) -> Int {
        if course.endMinutes > course.startMinutes { return course.startMinutes }
        return PeriodTable.slot(course.startPeriod, in: slots)?.startMinutes ?? course.startMinutes
    }

    private func resolvedEnd(_ course: Course) -> Int {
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

private struct WeekGridWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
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

struct CourseBlock: View {
    @ScaledMetric(relativeTo:.caption2) private var textScale: CGFloat = 1
    let course: Course
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 1 : 2) {
            Text(course.name)
                .font(compact ? .caption2.bold() : .caption.bold())
                .lineLimit(compact ? 2 : 3)
                .minimumScaleFactor(0.65)
            if !course.classroom.isEmpty {
                Text("@" + course.classroom)
                    .font(.system(size: (compact ? 8 : 10) * textScale))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(.secondary)
            }
            if !compact {
                Text(course.snapshot.timeText)
                    .font(.system(size: 9 * textScale))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(compact ? 3 : 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .glassEffect(.regular.tint(Color(hex: course.colorHex).opacity(0.55)).interactive(), in: .rect(cornerRadius: 10))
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
