import SwiftData
import SwiftUI

struct TodayView: View {
    @Query(sort: [SortDescriptor(\Course.startMinutes)]) private var courses: [Course]
    @AppStorage(SharedSettings.Key.semesterStart, store: SharedSettings.defaults) private var semesterStartRaw: Double = 0
    @Namespace private var motion
    @State private var toolbarZoom = ToolbarZoom()
    @State private var destination: Destination?
    @State private var feedback = AdditionFeedback()
    @State private var importOrigin: Source?
    @Environment(\.accessibilityReduceMotion) private var reduce
    // Preserve the actual row and hero that were tapped through dismissal.
    // Editing a time, deleting the class or a timer tick can replace either.
    @State private var origin: (date: Date, courses: [CourseSnapshot])?

    private enum Source: Hashable {
        case toolbar, empty, hero(UUID), today(UUID), tomorrow(UUID)
    }
    private struct Destination: Identifiable {
        let id: Source
        var course: Course? = nil
    }

    private func edit(_ occurrence: ClassOccurrence, from source: Source, at date: Date) {
        guard destination == nil, origin == nil, importOrigin == nil, let course = courses.first(where: { $0.id == occurrence.course.id }) else { return }
        ClassioTouch.action()
        origin = (date, courses.map(\.snapshot))
        destination = Destination(id: source, course: course)
    }

    private func releaseOrigin() {
        guard origin != nil else { return }
        withAnimation(reduce ? nil : .smooth(duration: 0.2)) { origin = nil }
    }

    private func card(_ item: ClassOccurrence, from source: Source, at date: Date, highlighted: Bool = false) -> some View {
        Button { edit(item, from: source, at: date) } label: {
            CourseCard(occurrence: item, highlighted: highlighted)
                .contentShape(.rect(cornerRadius: 22))
        }
        .buttonStyle(CardPress())
        .accessibilityIdentifier(source == .today(item.course.id) ? "todayCourse" : "tomorrowCourse")
        .cardZoomSource(source, in: motion, radius: 22)
    }

    private func startImport(_ source: Source) {
        guard destination == nil, origin == nil, importOrigin == nil else { return }
        ClassioTouch.action()
        importOrigin = source
        destination = Destination(id: source)
    }

    // Once the first courses are saved, the empty-state capsule no longer exists.
    private var useToolbarForReturn: Bool { importOrigin == .empty && !courses.isEmpty }

    private var semesterStart: Date { Date(timeIntervalSinceReferenceDate: semesterStartRaw) }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let date = origin?.date ?? context.date
                let snapshots = origin?.courses ?? courses.map(\.snapshot)
                let today = ScheduleQuery.day(date, courses: snapshots, semesterStart: semesterStart)
                let tomorrowDate = SemesterCalendar.nextDay(after: date)
                let tomorrow = ScheduleQuery.day(tomorrowDate, courses: snapshots, semesterStart: semesterStart)
                let next = ScheduleQuery.current(courses: snapshots, semesterStart: semesterStart, now: date)

                ScrollView {
                    VStack(spacing: 16) {
                        header(date: date).glassStage(0)
                        if snapshots.isEmpty {
                            emptyState.glassStage(1)
                        } else {
                            if let next {
                                let source = Source.hero(next.course.id)
                                NextClassHero(occurrence: next, now: date) { edit(next, from: source, at: date) }
                                    .cardZoomSource(source, in: motion, radius: 28)
                                    .glassStage(1)
                            }
                            SectionHeader(title: today.isEmpty ? L.t("今天没有课") : L.t("今天 · {0} 节课", today.count))
                                .glassStage(2)
                            GlassEffectContainer(spacing: 10) {
                                VStack(spacing: 10) {
                                    ForEach(today) { occurrence in
                                        card(occurrence, from: .today(occurrence.course.id), at: date, highlighted: occurrence.id == next?.id)
                                    }
                                }
                            }
                            .glassStage(2)
                            if !tomorrow.isEmpty {
                                SectionHeader(title: L.t("明天 · {0} 节课", tomorrow.count))
                                    .glassStage(3)
                                VStack(spacing: 10) {
                                    ForEach(tomorrow) { card($0, from: .tomorrow($0.course.id), at: date) }
                                }
                                .glassStage(3)
                            }
                        }
                    }
                    .padding()
                }
            }
            .glassEntrance()
            .containerBackground(.clear, for: .navigation)
            .navigationTitle(L.t("今天"))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    ToolbarGlassButton(zoom: toolbarZoom, symbol: "square.and.arrow.down",
                                       title: L.t("导入课表"), identifier: "importToolbar") {
                        startImport(.toolbar)
                    }
                }
                .sharedBackgroundVisibility(.hidden)
            }
            .fullScreenCover(item: $destination, onDismiss: {
                toolbarZoom.restore()
                importOrigin = nil
                releaseOrigin()
                feedback.editorDidDismiss()
            }) { target in
                Group {
                    if let course = target.course { CourseEditorView(course: course, feedback: feedback) }
                    else { ImportView(feedback: feedback) }
                }
                .background {
                    if !reduce && (target.id == .toolbar || target.course != nil) {
                        ZoomTransition(toolbar: target.id == .toolbar ? toolbarZoom : nil,
                                       onLanding: releaseOrigin)
                            .frame(width: 0, height: 0)
                    }
                }
                .motionDestination(target.id, in: motion)
            }
        }
        // First import removes the empty-state button. Return to the toolbar then.
        .toolbarZoomSource(useToolbarForReturn ? Source.empty : .toolbar,
                           rect: toolbarZoom.rect, in: motion)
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
                startImport(.empty)
            } label: {
                Label(L.t("导入课程表"), systemImage: "doc.viewfinder")
                    .font(.body.weight(.medium))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .frame(minHeight: 46)
                    .glassEffect(.regular.tint(.blue).interactive(), in: Capsule(style: .circular))
                    .contentShape(Capsule(style: .circular))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("importEmpty")
            .cardZoomSource(Source.empty, in: motion, radius: .infinity)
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
            .accessibilityIdentifier("nextCourse")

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
