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
    static let periodSlots = PeriodTable.defaultSlots
    static let useAppleIntelligence = false
    static var semesterStart = Date.distantPast
}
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
