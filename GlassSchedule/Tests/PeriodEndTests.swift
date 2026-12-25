import Foundation

// Run from GlassSchedule with
// swiftc -D IMAGE_TEST Shared/Core/{Language,ScheduleCore}.swift Tests/PeriodEndTests.swift -o /tmp/period-end-tests
@main
struct PeriodEndTests {
    static func main() {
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
    }
}
