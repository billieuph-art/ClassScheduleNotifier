import SwiftData
import SwiftUI

struct TodayView: View {
    @Query(sort: [SortDescriptor(\Course.startMinutes)]) private var courses: [Course]
    @AppStorage(SharedSettings.Key.semesterStart, store: SharedSettings.defaults) private var semesterStartRaw: Double = 0
    @Namespace private var motion
    @State private var destination: Destination?

    private enum Source: Hashable {
        case toolbar, empty, hero(UUID), today(UUID), tomorrow(UUID)
    }
    private struct Destination: Identifiable {
        let id: Source
        var course: Course? = nil
    }

    private func edit(_ occurrence: ClassOccurrence, from source: Source) {
        guard let course = courses.first(where: { $0.id == occurrence.course.id }) else { return }
        destination = Destination(id: source, course: course)
    }

    private func card(_ item: ClassOccurrence, from source: Source, highlighted: Bool = false) -> some View {
        Button { edit(item, from: source) } label: {
            CourseCard(occurrence: item, highlighted: highlighted)
                .contentShape(.rect(cornerRadius: 22))
        }
        .buttonStyle(CardPress())
        .accessibilityIdentifier(source == .today(item.course.id) ? "todayCourse" : "tomorrowCourse")
        .motionSource(source, in: motion, radius: 22)
    }

    private var semesterStart: Date { Date(timeIntervalSinceReferenceDate: semesterStartRaw) }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let snapshots = courses.map(\.snapshot)
                let today = ScheduleQuery.day(context.date, courses: snapshots, semesterStart: semesterStart)
                let tomorrowDate = context.date.addingTimeInterval(86_400)
                let tomorrow = ScheduleQuery.day(tomorrowDate, courses: snapshots, semesterStart: semesterStart)
                let next = ScheduleQuery.current(courses: snapshots, semesterStart: semesterStart, now: context.date)

                ScrollView {
                    VStack(spacing: 16) {
                        header(date: context.date)
                        if courses.isEmpty {
                            emptyState
                        } else {
                            if let next {
                                let source = Source.hero(next.course.id)
                                NextClassHero(occurrence: next, now: context.date) { edit(next, from: source) }
                                    .motionSource(source, in: motion, radius: 28)
                            }
                            SectionHeader(title: today.isEmpty ? L.t("今天没有课") : L.t("今天 · {0} 节课", today.count))
                            GlassEffectContainer(spacing: 10) {
                                VStack(spacing: 10) {
                                    ForEach(today) { occurrence in
                                        card(occurrence, from: .today(occurrence.course.id), highlighted: occurrence.id == next?.id)
                                    }
                                }
                            }
                            if !tomorrow.isEmpty {
                                SectionHeader(title: L.t("明天 · {0} 节课", tomorrow.count))
                                VStack(spacing: 10) {
                                    ForEach(tomorrow) { card($0, from: .tomorrow($0.course.id)) }
                                }
                            }
                        }
                    }
                    .padding()
                }
            }
            .background(GlassBackground())
            .navigationTitle(L.t("今天"))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L.t("导入课表"), systemImage: "square.and.arrow.down") { destination = Destination(id: .toolbar) }
                        .motionSource(Source.toolbar, in: motion, radius: 24)
                }
            }
            .fullScreenCover(item: $destination) { target in
                Group {
                    if let course = target.course { CourseEditorView(course: course) }
                    else { ImportView() }
                }
                .motionDestination(target.id, in: motion)
            }
        }
    }

    private func header(date: Date) -> some View {
        let week = SemesterCalendar.weekNumber(of: date, semesterStart: semesterStart)
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(date, format: .dateTime.month().day().weekday(.wide)).font(.title2.bold())
                Text(week >= 1 ? L.t("第 {0} 教学周", week) : L.t("尚未开学")).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            ContentUnavailableView(L.t("还没有课程"), systemImage: "calendar.badge.plus",
                                   description: Text(L.t("用截图、PDF 或日历文件导入课程表，也可以手动添加。")))
            Button(L.t("导入课程表"), systemImage: "doc.viewfinder") { destination = Destination(id: .empty) }
                .buttonStyle(.glassProminent)
                .motionSource(Source.empty, in: motion, radius: 24)
        }
        .padding(.vertical, 40)
    }
}

struct NextClassHero: View {
    let occurrence: ClassOccurrence
    let now: Date
    let open: () -> Void
    @State private var activityMessage: String?
    @State private var starting = false

    var body: some View {
        let course = occurrence.course
        let ongoing = occurrence.isOngoing(at: now)
        VStack(alignment: .leading, spacing: 12) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 12) {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            Label(ongoing ? L.t("正在上课") : L.t("下一节课"), systemImage: ongoing ? "book.fill" : "clock")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            heroTimer(ongoing: ongoing)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Label(ongoing ? L.t("正在上课") : L.t("下一节课"), systemImage: ongoing ? "book.fill" : "clock")
                                .font(.subheadline.weight(.semibold))
                            heroTimer(ongoing: ongoing)
                        }
                    }
                    .font(.subheadline.monospacedDigit())

                    Text(course.name).font(.largeTitle.bold()).lineLimit(2).minimumScaleFactor(0.7)

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) {
                            Label(course.classroom.isEmpty ? L.t("未设置教室") : course.classroom, systemImage: "mappin.and.ellipse")
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Label("\(course.periodText) · \(course.timeText)", systemImage: "clock")
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Label(course.classroom.isEmpty ? L.t("未设置教室") : course.classroom, systemImage: "mappin.and.ellipse")
                                .lineLimit(1)
                            Label("\(course.periodText) · \(course.timeText)", systemImage: "clock")
                                .lineLimit(1)
                        }
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)

                    if ongoing {
                        ProgressView(timerInterval: occurrence.start...occurrence.end, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                            .tint(Color(hex: course.colorHex))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(CardPress())

            Button(starting ? L.t("开启中…") : L.t("在灵动岛显示倒计时"), systemImage: "timer") {
                starting = true
                Task {
                    let result = await LiveActivityManager.shared.start(occurrence)
                    activityMessage = result.message
                    starting = false
                }
            }
            .buttonStyle(.glass)
            .disabled(starting)
        }
        .padding(20)
        .glassEffect(.regular.tint(Color(hex: course.colorHex).opacity(0.3)).interactive(), in: .rect(cornerRadius: 28))
        .alert(L.t("实时活动"), isPresented: Binding(get: { activityMessage != nil }, set: { if !$0 { activityMessage = nil } })) {
            Button(L.t("好"), role: .cancel) {}
        } message: {
            Text(activityMessage ?? "")
        }
    }

    @ViewBuilder
    private func heroTimer(ongoing: Bool) -> some View {
        if ongoing {
            Text("\(L.t("距下课 {0}", ""))\(occurrence.end, style: .timer)")
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        } else {
            Text(occurrence.start, style: .relative)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }
}
