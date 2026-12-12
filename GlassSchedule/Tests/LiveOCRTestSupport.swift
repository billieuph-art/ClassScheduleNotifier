// Platform adapters only. Timetable parsers, CourseDraft, and ScheduleImporter
// are compiled directly from their production sources by this regression.
import Foundation
import CoreGraphics

#if !IMAGE_TEST
enum TextExtractor {
    static func layoutDescription(_ items: [TextItem]) -> String { "" }
}
#endif
enum AIScheduleExtractor {
    static let isAvailable = false
    static func extract(from input: String, slots: [PeriodSlot]) async throws -> [CourseDraft] { [] }
}
enum SharedSettings {
    #if SNAPSHOT_TEST
    static let periodSlots = PeriodTable.cascade(count: 14, firstStartMinutes: 530,
                                                durationMinutes: 40, breakMinutes: 10)
    #else
    static let periodSlots = PeriodTable.defaultSlots
    #endif
    static let useAppleIntelligence = false
    static var semesterStart = Date.distantPast
}
#if !SNAPSHOT_TEST
struct Course {
    var name: String
    var classroom: String
    var teacher: String
    var major: String
    var weekday: Int
    var startPeriod: Int
    var endPeriod: Int
    var startMinutes: Int
    var endMinutes: Int
    var weeks: [Int]
}
#endif
