import SwiftData
import SwiftUI

struct TodayView: View {
    @Query(sort: [SortDescriptor(\Course.startMinutes)]) private var courses: [Course]
    @AppStorage(SharedSettings.Key.semesterStart, store: SharedSettings.defaults) private var semesterStartRaw: Double = 0
    @State private var showImport = false
    @State private var editing: Course?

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
                            if let next { NextClassHero(occurrence: next, now: context.date) }
                            SectionHeader(title: today.isEmpty ? L.t("今天没有课") : L.t("今天 · {0} 节课", today.count))
                            GlassEffectContainer(spacing: 10) {
                                VStack(spacing: 10) {
                                    ForEach(today) { occurrence in
                                        CourseCard(occurrence: occurrence, highlighted: occurrence.id == next?.id)
                                            .onTapGesture { editing = courses.first { $0.id == occurrence.course.id } }
                                    }
                                }
                            }
                            if !tomorrow.isEmpty {
                                SectionHeader(title: L.t("明天 · {0} 节课", tomorrow.count))
                                VStack(spacing: 10) {
                                    ForEach(tomorrow) { CourseCard(occurrence: $0) }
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
                    Button(L.t("导入课表"), systemImage: "square.and.arrow.down") { showImport = true }
                }
            }
            .sheet(isPresented: $showImport) { ImportView() }
            .sheet(item: $editing) { CourseEditorView(course: $0) }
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
            Button(L.t("导入课程表"), systemImage: "doc.viewfinder") { showImport = true }
                .buttonStyle(.glassProminent)
        }
        .padding(.vertical, 40)
    }
}

struct NextClassHero: View {
    let occurrence: ClassOccurrence
    let now: Date
    @State private var activityMessage: String?
    @State private var starting = false

    var body: some View {
        let course = occurrence.course
        let ongoing = occurrence.isOngoing(at: now)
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
