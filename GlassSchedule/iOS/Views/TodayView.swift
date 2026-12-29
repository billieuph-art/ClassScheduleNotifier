import SwiftData
import SwiftUI

struct TodayView: View {
    @Query(sort: [SortDescriptor(\Course.startMinutes)]) private var courses: [Course]
    @AppStorage(SharedSettings.Key.semesterStart, store: SharedSettings.defaults) private var semesterStartRaw: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var destination: CourseRoute?
    @State private var feedback = AdditionFeedback()
    @State private var emptyOrigin = AdditionOrigin()

    private func edit(_ occurrence: ClassOccurrence, from origin: AdditionOrigin) {
        guard let course = courses.first(where: { $0.id == occurrence.course.id }) else { return }
        CourseRoute.present(.edit(course), from: origin, reduce: reduce, in: $destination)
    }

    private func card(_ item: ClassOccurrence, today: Bool, highlighted: Bool = false) -> some View {
        CourseSourceButton(identifier: today ? "todayCourse" : "tomorrowCourse",
                           open: { edit(item, from: $0) }) {
            CourseCard(occurrence: item, highlighted: highlighted)
                .contentShape(.rect(cornerRadius: 22))
        }
    }

    private var semesterStart: Date { Date(timeIntervalSinceReferenceDate: semesterStartRaw) }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let snapshots = courses.map(\.snapshot)
                let today = ScheduleQuery.day(context.date, courses: snapshots, semesterStart: semesterStart)
                let tomorrowDate = SemesterCalendar.nextDay(after: context.date)
                let tomorrow = ScheduleQuery.day(tomorrowDate, courses: snapshots, semesterStart: semesterStart)
                let next = ScheduleQuery.current(courses: snapshots, semesterStart: semesterStart, now: context.date)

                ScrollView {
                    VStack(spacing: 16) {
                        header(date: context.date)
                        if courses.isEmpty {
                            emptyState
                        } else {
                            if let next {
                                NextClassHero(occurrence: next, now: context.date) { edit(next, from: $0) }
                            }
                            SectionHeader(title: today.isEmpty ? L.t("今天没有课") : L.t("今天 · {0} 节课", today.count))
                            GlassEffectContainer(spacing: 10) {
                                VStack(spacing: 10) {
                                    ForEach(today) { occurrence in
                                        card(occurrence, today: true, highlighted: occurrence.id == next?.id)
                                    }
                                }
                            }
                            if !tomorrow.isEmpty {
                                SectionHeader(title: L.t("明天 · {0} 节课", tomorrow.count))
                                VStack(spacing: 10) {
                                    ForEach(tomorrow) { card($0, today: false) }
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
                    CourseToolbarButton(title: L.t("导入课表"), symbol: "square.and.arrow.down", origin: feedback.origin) {
                        CourseRoute.present(.importTable, from: feedback.origin, reduce: reduce, in: $destination)
                    }
                    .accessibilityIdentifier("importToolbar")
                }
            }
            .courseCover(item: $destination, feedback: feedback)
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
            Button {
                CourseRoute.present(.importTable, from: emptyOrigin, reduce: reduce, in: $destination,
                                    successFrame: feedback.origin.frame)
            } label: {
                Label(L.t("导入课程表"), systemImage: "doc.viewfinder")
                    .font(.body.weight(.medium))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .frame(minHeight: 46)
                    .background(.blue.gradient, in: Capsule(style: .circular))
                    .contentShape(Capsule(style: .circular))
            }
            .buttonStyle(CardPress())
            .accessibilityIdentifier("importEmpty")
            .background(emptyOrigin.marker)
        }
        .padding(.vertical, 40)
    }
}

struct NextClassHero: View {
    let occurrence: ClassOccurrence
    let now: Date
    let open: (AdditionOrigin) -> Void
    @State private var activityMessage: String?
    @State private var starting = false

    var body: some View {
        let course = occurrence.course
        let ongoing = occurrence.isOngoing(at: now)
        VStack(alignment: .leading, spacing: 12) {
            CourseSourceButton(identifier: "nextCourse", open: open) {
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

            Button(starting ? L.t("开启中…") : L.t("在灵动岛显示倒计时"), systemImage: "timer") {
                ClassioTouch.action()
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
