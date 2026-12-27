import SwiftData
import SwiftUI

struct CourseEditorView: View {
    private let course: Course?
    private let returnFrame: CGRect?
    private let closeEditor: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    @State private var name = ""
    @State private var classroom = ""
    @State private var teacher = ""
    @State private var major = SharedSettings.defaultMajor
    @State private var weekday = 1
    @State private var startPeriod = 1
    @State private var endPeriod = 2
    @State private var start = Date.now
    @State private var end = Date.now
    @State private var weeks: [Int] = []
    @State private var weekRange: ClosedRange<Int>?
    @State private var invalidWeekInput: String?
    private let feedback: AdditionFeedback
    @State private var saved = false
    @State private var errorMessage: String?
    @State private var color = Color.blue
    @State private var notes = ""
    @State private var confirmDelete = false

    private let slots = SharedSettings.periodSlots

    init(course: Course?, feedback: AdditionFeedback, returnFrame: CGRect? = nil,
         closeEditor: (() -> Void)? = nil) {
        self.closeEditor = closeEditor
        self.feedback = feedback
        self.returnFrame = returnFrame
        self.course = course
        let slots = SharedSettings.periodSlots
        guard let course else {
            let initial = PeriodTable.initialInterval(in: slots)
            _startPeriod = State(initialValue: initial.first)
            _endPeriod = State(initialValue: initial.last)
            _start = State(initialValue: SemesterCalendar.date(on: .now, minutes: initial.start))
            _end = State(initialValue: SemesterCalendar.date(on: .now, minutes: initial.end))
            return
        }
        _name = State(initialValue: course.name)
        _classroom = State(initialValue: course.classroom)
        _teacher = State(initialValue: course.teacher)
        _major = State(initialValue: course.major)
        _weekday = State(initialValue: course.weekday)
        _startPeriod = State(initialValue: course.startPeriod)
        _endPeriod = State(initialValue: course.endPeriod)
        _start = State(initialValue: SemesterCalendar.date(on: .now, minutes: course.startMinutes))
        _end = State(initialValue: SemesterCalendar.date(on: .now, minutes: course.endMinutes))
        _weeks = State(initialValue: course.weeks)
        _weekRange = State(initialValue: course.weekRange)
        _color = State(initialValue: Color(hex: course.colorHex))
        _notes = State(initialValue: course.notes)
    }

    private var periodChoices: [Int] {
        // The printed schedule may contain periods removed from Settings.
        Set(slots.map(\.index) + [startPeriod, endPeriod, course?.startPeriod ?? 0, course?.endPeriod ?? 0])
            .filter { $0 > 0 }.sorted()
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(L.t("课程")) {
                    TextField(L.t("课程名称"), text: $name)
                        .accessibilityIdentifier("courseName")
                    TextField(L.t("教室"), text: $classroom)
                    TextField(L.t("教师"), text: $teacher)
                    TextField(L.t("专业（用于资料归档文件夹）"), text: $major.displayedMajor)
                    ColorPicker(L.t("颜色"), selection: $color, supportsOpacity: false)
                }
                Section(L.t("时间")) {
                    Picker(L.t("星期"), selection: $weekday.tactile()) {
                        ForEach(1...7, id: \.self) { Text(L.day($0)).tag($0) }
                    }
                    Picker(L.t("开始节次"), selection: $startPeriod.tactile()) {
                        Text(L.t("不设节次（自定义时间）")).tag(0)
                        ForEach(periodChoices, id: \.self) { Text(L.t("第{0}节", $0)).tag($0) }
                    }
                    .onChange(of: startPeriod) { _, value in
                        if value == 0 { endPeriod = 0 }
                        else if endPeriod < value { endPeriod = value }
                        applySlotTime(value, isStart: true)
                    }
                    Picker(L.t("结束节次"), selection: $endPeriod.tactile()) {
                        if startPeriod == 0 { Text(L.t("不设节次")).tag(0) }
                        else { ForEach(periodChoices.filter { $0 >= startPeriod }, id: \.self) { Text(L.t("第{0}节", $0)).tag($0) } }
                    }
                    .onChange(of: endPeriod) { _, value in applySlotTime(value, isStart: false) }
                    DatePicker(L.t("上课时间"), selection: $start.tactile(), displayedComponents: .hourAndMinute)
                    DatePicker(L.t("下课时间"), selection: $end.tactile(), displayedComponents: .hourAndMinute)
                    if minutes(end) <= minutes(start) {
                        Text(L.t("下课时间须晚于上课时间。")).font(.footnote).foregroundStyle(.red)
                    }
                }
                Section(L.t("周次归属")) {
                    WeekSelectionEditor(weeks: $weeks, bounds: $weekRange, invalidInput: $invalidWeekInput)
                }
                Section(L.t("备注")) {
                    TextField(L.t("备注"), text: $notes, axis: .vertical)
                }
                if course != nil {
                    Section {
                        Button(L.t("删除课程"), role: .destructive) { ClassioTouch.action(); confirmDelete = true }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(GlassBackground())
            .background(feedback.anchor)
            .alert(L.t("保存失败"), isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button(L.t("好"), role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .navigationTitle(course == nil ? L.t("添加课程") : L.t("编辑课程"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L.t("取消"), systemImage: "xmark", role: .cancel) { close() }
                        .accessibilityIdentifier("cancelCourse")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L.t("保存"), systemImage: "checkmark", role: .confirm) { save() }
                        .accessibilityIdentifier("saveCourse")
                        .disabled(!canSave)
                }
            }
            .confirmationDialog(L.t("确定删除这门课程？已归类的资料记录也会删除（照片本身不受影响）。"),
                                isPresented: $confirmDelete, titleVisibility: .visible) {
                Button(L.t("删除"), role: .destructive) {
                    if let course { context.delete(course) }
                    guard persist() else { return }
                    Task { await AppCoordinator.shared.refreshAll() }
                    close()
                }
            }
        }
    }

    private func close() {
        ClassioTouch.action()
        if let closeEditor { closeEditor() } else { dismiss() }
    }

    private func applySlotTime(_ period: Int, isStart: Bool) {
        // A picker change should never reset the opposite, printed clock.
        guard period > 0 else { return }
        let slot = PeriodTable.slot(period, in: slots)
        if isStart {
            let value = course?.startPeriod == period ? course?.startMinutes : slot?.startMinutes
            if let value { start = SemesterCalendar.date(on: .now, minutes: value) }
        } else {
            let value = course?.endPeriod == period ? course?.endMinutes : slot?.endMinutes
            if let value { end = SemesterCalendar.date(on: .now, minutes: value) }
        }
    }

    private var canSave: Bool {
        !saved && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        invalidWeekInput == nil && minutes(end) > minutes(start)
    }

    private func persist() -> Bool {
        do {
            try context.save()
            saved = true
            return true
        } catch {
            context.rollback()
            errorMessage = error.localizedDescription
            return false
        }
    }

    private func minutes(_ date: Date) -> Int {
        let c = SemesterCalendar.calendar.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    private func save() {
        guard canSave else { return }
        if course == nil { feedback.prepare() }
        let target = course ?? Course(name: name, major: major, weekday: weekday, startPeriod: startPeriod,
                                      endPeriod: endPeriod, startMinutes: 0, endMinutes: 0)
        target.name = name.trimmingCharacters(in: .whitespaces)
        target.classroom = classroom
        target.teacher = teacher
        target.major = major
        target.weekday = weekday
        target.startPeriod = startPeriod
        target.endPeriod = max(startPeriod, endPeriod)
        target.startMinutes = minutes(start)
        target.endMinutes = minutes(end)
        target.weeks = weeks
        target.weekRange = weeks.isEmpty ? nil : weekRange
        target.colorHex = color.hexString
        target.notes = notes
        if course == nil { context.insert(target) }
        guard persist() else { return }
        if course == nil {
            feedback.committed(to: returnFrame, dismiss: dismiss)
        } else {
            close()
            Task { await AppCoordinator.shared.refreshAll() }
        }
    }
}

extension Color {
    var hexString: String {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "%02X%02X%02X", Int(max(0, min(1, r)) * 255), Int(max(0, min(1, g)) * 255), Int(max(0, min(1, b)) * 255))
    }
}
