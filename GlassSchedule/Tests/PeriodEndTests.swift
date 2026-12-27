import Foundation

// Run from GlassSchedule with
// swiftc -D IMAGE_TEST Shared/Core/{Language,ScheduleCore}.swift Tests/PeriodEndTests.swift -o /tmp/period-end-tests
@main
struct PeriodEndTests {
    static func main() async {
        let daily = PeriodTable.defaultSlots
        func next(_ slots: [PeriodSlot], gap: Int = 10, duration: Int = 45, first: Int = 480) -> PeriodSlot? {
            PeriodTable.nextSlot(after: slots, firstStartMinutes: first,
                                 durationMinutes: duration, breakMinutes: gap)
        }
        precondition(next([]) == PeriodSlot(index: 1, startMinutes: 480, endMinutes: 525))
        precondition(next([daily[0]]) == daily[1])
        precondition(next(daily) == nil, "The last default period already ends at 23:59")
        let short = next(Array(daily.dropLast()))
        precondition(short == PeriodSlot(index: 14, startMinutes: 1415, endMinutes: 1439))
        precondition(next(Array(daily.dropLast()) + [short!]) == nil)
        precondition(next([], first: 1434) == PeriodSlot(index: 1, startMinutes: 1434, endMinutes: 1439))
        precondition(next([], first: 1435) == nil)
        precondition(next([PeriodSlot(index: 1, startMinutes: 1449, endMinutes: 1494)]) == nil)
        var checks = 0
        for end in 1...1439 {
            for gap in [0, 5, 10, 30, 60] {
                for length in [5, 45, 120] {
                    let last = PeriodSlot(index: 1, startMinutes: end - 1, endMinutes: end)
                    let candidate = next([last], gap: gap, duration: length)
                    if let candidate {
                        precondition(candidate.startMinutes == end + gap)
                        precondition(candidate.endMinutes == min(end + gap + length, 1439))
                        precondition(candidate.endMinutes - candidate.startMinutes >= 5)
                        precondition(TimeFormat.minutes(from: TimeFormat.string(candidate.endMinutes)) == candidate.endMinutes)
                    } else {
                        precondition(end + gap + 5 > 1439)
                    }
                    checks += 1
                }
            }
        }
        print("PASS period boundaries", checks)
        let single = [PeriodSlot(index: 1, startMinutes: 840, endMinutes: 885)]
        precondition(PeriodTable.initialInterval(in: single) == (1, 1, 840, 885))
        precondition(PeriodTable.interval(from: 1, through: 2, in: single) == nil)
        precondition(PeriodTable.interval(from: 0, through: 0, in: daily) == nil)
        precondition(PeriodTable.initialInterval(in: daily) == (1, 2, 480, 580))
        precondition(PeriodTable.interval(from: 1, through: 1,
            in: [PeriodSlot(index: 1, startMinutes: 620, endMinutes: 510)]) == nil)
        for invalid in ["-030", "+005", "8::01", "12:", "12:60", "24:00", "8:-0"] {
            precondition(TimeFormat.minutes(from: invalid) == nil)
        }
        verifyCalendarAndReminders()
        await verifyRescheduling()
    }

    @MainActor
    private static func verifyRescheduling() async {
        let queue = ScheduleUpdateQueue()
        var pending: [Int] = []
        var paused: CheckedContinuation<Void, Never>?
        let adding = queue.replace {
            await withCheckedContinuation { paused = $0 }
            pending.append(1) // Model an in-flight system call that completes after cancellation.
        }
        while paused == nil { await Task.yield() }
        var staleRan = false
        let editing = queue.replace { staleRan = true }
        let removing = queue.replace { pending.removeAll() }
        paused?.resume()
        await removing.value
        await adding.value
        await editing.value
        precondition(!staleRan && pending.isEmpty)
        print("PASS rapid add, edit and delete leave no stale reminders")
    }

    // Also run with TZ=America/Los_Angeles to cover the spring and fall clock changes.
    private static func verifyCalendarAndReminders() {
        let cal = SemesterCalendar.calendar
        func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
            cal.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
        }
        func lesson(_ day: Int, _ start: Int, _ duration: Int = 40, weeks: [Int] = []) -> CourseSnapshot {
            CourseSnapshot(id: UUID(), name: "Physics", classroom: "", teacher: "", major: "", weekday: day,
                           startPeriod: 0, endPeriod: 0, startMinutes: start, endMinutes: start + duration,
                           weeks: weeks, colorHex: "009966")
        }
        let term = date(3, 2)
        // The default fall date may be a Tuesday. Even an older Sunday
        // selection must use the same Monday as the week view and materials.
        for day in 1...6 {
            let raw = date(9, day, 15, 20)
            let monday = SemesterCalendar.semesterStart(forTeachingWeek: 1, referenceDate: raw)
            precondition(monday == date(8, 31))
            precondition(SemesterCalendar.weekNumber(of: date(8, 31), semesterStart: raw) == 1)
            precondition(SemesterCalendar.weekNumber(of: date(9, 7), semesterStart: raw) == 2)
            let first = ScheduleQuery.day(date(8, 31), courses: [lesson(1, 480, weeks: [1])], semesterStart: raw)
            precondition(first.map(\.start) == [date(8, 31, 8)])
        }
        for (month, sunday) in [(3, 8), (11, 1)] {
            let day = date(month, sunday)
            let result = ScheduleQuery.day(day, courses: [lesson(7, 480), lesson(7, 1400, 30), lesson(1, 15)],
                                           semesterStart: term)
            precondition(result.map(\.start) == [date(month, sunday, 8), date(month, sunday, 23, 20)])
            precondition(result.map(\.end) == [date(month, sunday, 8, 40), date(month, sunday, 23, 50)])
            precondition(SemesterCalendar.nextDay(after: date(month, sunday, 0, 10)) == date(month, sunday + 1))
            precondition(SemesterCalendar.nextDay(after: date(month, sunday, 23, 55)) == date(month, sunday + 1))
        }
        let now = date(3, 2, 8, 20)
        let full = [lesson(1, 480), lesson(1, 515)] + (0..<60).map { lesson(2 + $0 / 12, 490 + ($0 % 12) * 60) }
        let queue = ScheduleQuery.reminders(courses: full, semesterStart: term, now: now, leadMinutes: 20)
        precondition(queue.count == 60 && queue.first?.fire == date(3, 3, 7, 50))
        precondition(queue.last?.occurrence.course.id == full.last?.id)
        precondition(queue.allSatisfy { $0.fire > now && $0.occurrence.start.timeIntervalSince($0.fire) == 1200 })
        let start = date(3, 9, 0, 15)
        var early = lesson(1, 15, weeks: [2,4,6])
        let midnight = ScheduleQuery.reminders(courses: [early], semesterStart: term, now: now, leadMinutes: 35)
        precondition(midnight.count == 1 && midnight[0].fire == date(3, 8, 23, 40))
        precondition(ScheduleQuery.scheduledClass(course: early, start: start, semesterStart: term, now: now)?.week == 2)
        early.weeks = [1,3,5]
        precondition(ScheduleQuery.scheduledClass(course: early, start: start, semesterStart: term, now: now) == nil)
        early.weeks = [2]
        early.weekday = 2
        precondition(ScheduleQuery.scheduledClass(course: early, start: start, semesterStart: term, now: now) == nil)
        early.weekday = 1
        early.startMinutes += 5
        precondition(ScheduleQuery.scheduledClass(course: early, start: start, semesterStart: term, now: now) == nil)
        early.startMinutes -= 5
        precondition(ScheduleQuery.scheduledClass(course: early, start: start, semesterStart: term,
                                                now: date(3, 9, 0, 55)) == nil)
        precondition(ScheduleQuery.reminders(courses: [], semesterStart: term, now: now, leadMinutes: 20).isEmpty)
        let neighbours = ScheduleQuery.day(term, courses: [lesson(1, 480, 45), lesson(1, 535, 45)], semesterStart: term)
        func match(_ minute: Int) -> Int? {
            ScheduleQuery.classForPhoto(at: SemesterCalendar.date(on: term, minutes: minute),
                                        in: neighbours, tolerance: 600)?.course.startMinutes
        }
        precondition(match(469) == nil && match(470) == 480 && match(524) == 480)
        precondition(match(530) == 480 && match(531) == 535 && match(535) == 535 && match(591) == nil)
        let adjacent = ScheduleQuery.day(term, courses: [lesson(1, 480, 45), lesson(1, 525, 45)], semesterStart: term)
        precondition(ScheduleQuery.classForPhoto(at: date(3, 2, 8, 45), in: adjacent, tolerance: 600)?.course.startMinutes == 525)
        print("PASS local dates, reminder capacity, edited, past and removed classes", cal.timeZone.identifier)
    }
}
