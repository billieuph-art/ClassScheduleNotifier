import Foundation

/// 一节课在作息表里的时间段，例如第 1 节 08:00–08:45。
struct PeriodSlot: Codable, Hashable, Identifiable {
    var index: Int
    var startMinutes: Int
    var endMinutes: Int
    var id: Int { index }
}

enum PeriodTable {
    /// 默认作息含 14 节，兼容多数高职/本科「节数」列到 14 的课表。
    static let defaultSlots: [PeriodSlot] = [
        ("08:00", "08:45"), ("08:55", "09:40"), ("10:00", "10:45"), ("10:55", "11:40"),
        ("14:00", "14:45"), ("14:55", "15:40"), ("16:00", "16:45"), ("16:55", "17:40"),
        ("19:00", "19:45"), ("19:55", "20:40"), ("20:50", "21:35"), ("21:45", "22:30"),
        ("22:40", "23:25"), ("23:30", "23:59"),
    ].enumerated().map { offset, pair in
        PeriodSlot(index: offset + 1,
                   startMinutes: TimeFormat.minutes(from: pair.0) ?? 0,
                   endMinutes: TimeFormat.minutes(from: pair.1) ?? 0)
    }

    /// Match the bulk scheduler's end-of-day limit. Keep a shorter final period
    /// only when at least five minutes remain on the same calendar day.
    static func nextSlot(after slots: [PeriodSlot], firstStartMinutes: Int,
                         durationMinutes: Int, breakMinutes: Int) -> PeriodSlot? {
        let latestEnd = 24 * 60 - 1
        let start: Int
        if let last = slots.last {
            guard (0...latestEnd).contains(last.endMinutes) else { return nil }
            start = last.endMinutes + max(0, min(breakMinutes, 120))
        } else {
            start = firstStartMinutes
        }
        guard start >= 0, start <= latestEnd - 5 else { return nil }
        let end = min(latestEnd, start + max(5, min(durationMinutes, 180)))
        return PeriodSlot(index: slots.count + 1, startMinutes: start, endMinutes: end)
    }

    static func slot(_ period: Int, in slots: [PeriodSlot]) -> PeriodSlot? {
        slots.first { $0.index == period }
    }

    /// Never replace just one endpoint when a timetable has more periods
    /// than the device's bell schedule, or when a custom slot is invalid.
    static func interval(from first: Int, through last: Int, in slots: [PeriodSlot]) -> (start: Int, end: Int)? {
        guard first > 0, last >= first,
              let a = slot(first, in: slots), let b = slot(last, in: slots),
              a.startMinutes >= 0, a.endMinutes > a.startMinutes, b.endMinutes > b.startMinutes,
              b.endMinutes < 1440, first == last || a.endMinutes <= b.startMinutes else { return nil }
        return (a.startMinutes, b.endMinutes)
    }

    static func initialInterval(in slots: [PeriodSlot]) -> (first: Int, last: Int, start: Int, end: Int) {
        if let pair = interval(from: 1, through: 2, in: slots) { return (1, 2, pair.start, pair.end) }
        if let first = slots.first, let pair = interval(from: first.index, through: first.index, in: slots) {
            return (first.index, first.index, pair.start, pair.end)
        }
        return (0, 0, 480, 575)
    }

    /// 把开始/结束时间映射回最接近的节次。
    static func periods(startMinutes: Int, endMinutes: Int, in slots: [PeriodSlot]) -> (Int, Int)? {
        guard !slots.isEmpty else { return nil }
        let start = slots.min { abs($0.startMinutes - startMinutes) < abs($1.startMinutes - startMinutes) }!
        let end = slots.min { abs($0.endMinutes - endMinutes) < abs($1.endMinutes - endMinutes) }!
        return (start.index, max(start.index, end.index))
    }

    /// Import must not invent a period label for a different clock time.
    static func exactPeriods(startMinutes: Int, endMinutes: Int, in slots: [PeriodSlot]) -> (Int, Int)? {
        guard let start = slots.first(where: { $0.startMinutes == startMinutes }),
              let end = slots.first(where: { $0.endMinutes == endMinutes && $0.index >= start.index })
        else { return nil }
        return (start.index, end.index)
    }

    /// 按「每节课时长 + 课间休息」从第一节上课时间起连续排完所有节次。
    /// 例：首节 08:50、时长 40、课间 10 → 08:50–09:30、09:40–10:20、10:30–11:10…
    static func cascade(count: Int, firstStartMinutes: Int, durationMinutes: Int, breakMinutes: Int) -> [PeriodSlot] {
        let duration = max(5, min(durationMinutes, 180))
        let gap = max(0, min(breakMinutes, 120))
        let count = max(1, min(count, 20))
        var start = max(0, min(firstStartMinutes, 24 * 60 - duration - 1))
        var result: [PeriodSlot] = []
        for index in 1...count {
            let end = min(start + duration, 24 * 60 - 1)
            result.append(PeriodSlot(index: index, startMinutes: start, endMinutes: max(start + 1, end)))
            start = end + gap
            if start >= 24 * 60 - 5 { break }
        }
        return result
    }
}

enum TimeFormat {
    static func string(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    /// 支持 "8:00"、"08：00"、"0800" 等写法。
    static func minutes(from text: String) -> Int? {
        let cleaned = text.replacingOccurrences(of: "：", with: ":").trimmingCharacters(in: .whitespaces)
        let parts = cleaned.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return nil }
        if parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]), (0..<24).contains(h), (0..<60).contains(m) {
            return h * 60 + m
        }
        if cleaned.count == 4, let value = Int(cleaned), value >= 0, value / 100 < 24, value % 100 < 60 {
            return (value / 100) * 60 + value % 100
        }
        return nil
    }
}

enum WeekdayName {
    private static let names = ["一", "二", "三", "四", "五", "六", "日"]

    static func short(_ weekday: Int) -> String {
        guard (1...7).contains(weekday) else { return "?" }
        return names[weekday - 1]
    }

    static func full(_ weekday: Int) -> String { "周" + short(weekday) }

    /// 从文本中识别星期：周一 / 星期一 / 今天 / Mon。
    /// `allowBare` 用于表格表头，允许单独的「一」「二」…「日」。
    static func detect(in text: String, allowBare: Bool = false) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        if trimmed.contains("今天") {
            // 「今天 11/23」优先用截图日期，避免导入日与课表日不一致时列错位
            if let date = Self.dateInHeader(trimmed) {
                return SemesterCalendar.weekday(of: date)
            }
            return SemesterCalendar.weekday(of: .now)
        }
        if trimmed.contains("明天") {
            if let date = Self.dateInHeader(trimmed) {
                // The printed date already belongs to the "tomorrow" column.
                return SemesterCalendar.weekday(of: date)
            }
            return SemesterCalendar.weekday(of: SemesterCalendar.nextDay(after: .now))
        }
        for (i, n) in names.enumerated() {
            for prefix in ["周", "星期", "礼拜"] where trimmed.contains(prefix + n) { return i + 1 }
        }
        if trimmed.contains("周天") || trimmed.contains("星期天") { return 7 }
        let english = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
        // A subject such as "Monetary Theory" or "French Friendship"
        // must not be mistaken for an earlier weekday in the same row.
        if let match = lowered.range(of: #"(?<![a-z])(?:mon(?:day)?|tue(?:s(?:day)?)?|wed(?:nesday)?|thu(?:rs?(?:day)?)?|fri(?:day)?|sat(?:urday)?|sun(?:day)?)(?![a-z])"#,
                                     options: .regularExpression),
           let index = english.firstIndex(of: String(lowered[match].prefix(3))) {
            return index + 1
        }
        if allowBare {
            if trimmed == "天" { return 7 }
            // 「今天 11/23」里的「今天」已处理；光秃的「一」只在表头用
            if let index = names.firstIndex(of: trimmed) { return index + 1 }
        }
        return nil
    }

    /// 解析表头里的「11/23」「11-23」「11.23」。
    private static func dateInHeader(_ text: String) -> Date? {
        guard let match = text.range(of: #"(?<!\d)(?:\d{4}[/.-])?\d{1,2}[/.-]\d{1,2}(?!\d)"#, options: .regularExpression) else { return nil }
        let snippet = String(text[match])
        let parts = snippet.split { "/.-".contains($0) }.compactMap { Int($0) }
        guard parts.count == 2 || parts.count == 3 else { return nil }
        let month = parts[parts.count - 2], day = parts[parts.count - 1]
        let cal = SemesterCalendar.calendar
        var year = cal.component(.year, from: .now)
        let currentMonth = cal.component(.month, from: .now)
        if month - currentMonth > 6 { year -= 1 }
        if currentMonth - month > 6 { year += 1 }
        if parts.count == 3 { year = parts[0] }
        guard let date = cal.date(from: DateComponents(year: year, month: month, day: day)),
              cal.component(.month, from: date) == month, cal.component(.day, from: date) == day else { return nil }
        return date
    }
}

/// 跨设备（iPhone / 小组件 / Apple Watch）传递的轻量课程数据。
struct CourseSnapshot: Codable, Hashable, Identifiable {
    var id: UUID
    var name: String
    var classroom: String
    var teacher: String
    var major: String
    /// 1 = 周一 … 7 = 周日
    var weekday: Int
    var startPeriod: Int
    var endPeriod: Int
    var startMinutes: Int
    var endMinutes: Int
    /// 上课周次；为空表示每周都上。
    var weeks: [Int]
    var colorHex: String

    var periodText: String {
        guard startPeriod > 0 else { return L.t("自定义时间") }
        return startPeriod == endPeriod ? L.t("第{0}节", startPeriod) : L.t("第{0}-{1}节", startPeriod, endPeriod)
    }

    var timeText: String {
        "\(TimeFormat.string(startMinutes))–\(TimeFormat.string(endMinutes))"
    }

    func occurs(inWeek week: Int) -> Bool {
        weeks.isEmpty || weeks.contains(week)
    }
}

/// The sidebar is a guide, not a new bell schedule. Keep it stable across
/// week changes and never manufacture a break inside a printed block.
struct WeekGridRow: Hashable, Identifiable {
    let first: Int
    let last: Int
    let startMinutes: Int
    let endMinutes: Int
    var id: Self { self }
    var label: String { first == last ? "\(first)" : "\(first)–\(last)" }

    static func rows(for courses: [CourseSnapshot], slots: [PeriodSlot]) -> [Self] {
        let timed = courses.filter { $0.endMinutes > $0.startMinutes }
        let numbered = Set(timed.filter { $0.startPeriod > 0 && $0.endPeriod >= $0.startPeriod }.map {
            Self(first: $0.startPeriod, last: $0.endPeriod, startMinutes: $0.startMinutes, endMinutes: $0.endMinutes)
        })
        if timed.isEmpty || (!numbered.isEmpty && numbered.allSatisfy({
            PeriodTable.slot($0.first, in: slots)?.startMinutes == $0.startMinutes &&
            PeriodTable.slot($0.last, in: slots)?.endMinutes == $0.endMinutes
        })) {
            return slots.map { Self(first: $0.index, last: $0.index, startMinutes: $0.startMinutes, endMinutes: $0.endMinutes) }
        }
        let blocks = numbered.sorted { $0.first < $1.first }
        if !blocks.isEmpty && zip(blocks, blocks.dropFirst()).allSatisfy({
            $0.last < $1.first && $0.endMinutes <= $1.startMinutes
        }) {
            return blocks
        }
        // Clock-only courses, or two schools using different hours for
        // the same period, have no single valid set of period labels.
        guard let start = timed.map(\.startMinutes).min(), let end = timed.map(\.endMinutes).max() else { return [] }
        return stride(from: start / 60 * 60, to: end, by: 60).map {
            Self(first: 0, last: 0, startMinutes: $0, endMinutes: min(1440, $0 + 60))
        }
    }
}

struct ClassOccurrence: Identifiable, Hashable {
    var course: CourseSnapshot
    var start: Date
    var end: Date
    var week: Int
    var id: String { "\(course.id.uuidString)-\(Int(start.timeIntervalSince1970))" }

    func isOngoing(at date: Date = .now) -> Bool { start <= date && date < end }
}

enum SemesterCalendar {
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.firstWeekday = 2
        c.locale = Locale(identifier: "zh_CN")
        c.timeZone = .current
        return c
    }

    static func weekday(of date: Date) -> Int {
        let w = calendar.component(.weekday, from: date)
        return w == 1 ? 7 : w - 1
    }

    /// 教学周：开学当周为第 1 周。
    static func weekNumber(of date: Date, semesterStart: Date) -> Int {
        let cal = calendar
        let firstMonday = cal.dateInterval(of: .weekOfYear, for: semesterStart)?.start ?? cal.startOfDay(for: semesterStart)
        let days = cal.dateComponents([.day], from: firstMonday, to: cal.startOfDay(for: date)).day ?? 0
        return Int(floor(Double(days) / 7.0)) + 1
    }

    /// 根据「第 N 周」反推开学周一，使 referenceDate 落在第 N 教学周。
    static func semesterStart(forTeachingWeek week: Int, referenceDate: Date = .now) -> Date? {
        guard (1...30).contains(week) else { return nil }
        let cal = calendar
        let weekStart = cal.dateInterval(of: .weekOfYear, for: referenceDate)?.start ?? cal.startOfDay(for: referenceDate)
        return cal.date(byAdding: .day, value: -(week - 1) * 7, to: weekStart)
    }

    static func nextDay(after date: Date) -> Date {
        let cal = calendar
        return cal.dateInterval(of: .day, for: date)?.end
            ?? cal.startOfDay(for: date).addingTimeInterval(86_400)
    }

    static func date(on day: Date, minutes: Int) -> Date {
        // Bell times are local wall times. A day with a clock change can
        // contain 23 or 25 hours, so elapsed time from midnight is unsafe.
        let cal = calendar
        if (0..<1440).contains(minutes),
           let time = cal.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day,
                               matchingPolicy: .nextTimePreservingSmallerComponents, repeatedTimePolicy: .first) {
            return time
        }
        return cal.startOfDay(for: day).addingTimeInterval(TimeInterval(minutes) * 60)
    }
}

/// 从超星等截图顶栏「第13周 (本周)」识别当前教学周（不含「第1-16周」区间）。
enum TeachingWeekDetector {
    private static let pattern = try! NSRegularExpression(
        pattern: #"第\s*(\d{1,2})\s*[周週](?:\s*[（(]\s*本[周週]\s*[）)])?"#
    )

    static func currentWeek(in text: String) -> Int? {
        let ns = text as NSString
        let matches = pattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var best: Int?
        for match in matches {
            guard match.numberOfRanges >= 2, let r = Range(match.range(at: 1), in: text),
                  let week = Int(text[r]), (1...30).contains(week) else { continue }
            let full = ns.substring(with: match.range)
            // 跳过「第1-16周」这类上课周次区间
            if full.contains("-") || full.contains("－") || full.contains("—") || full.contains("~") { continue }
            if full.contains("本周") || full.contains("本週") { return week }
            if best == nil { best = week }
        }
        return best
    }
}

/// 截图导入时的上课周次范围：可自动保留格子里的单双周，也可手动统一覆盖。
enum ImportWeekScope: String, CaseIterable, Identifiable {
    /// 保留每门课识别到的周次（含单周/双周），不整表覆盖
    case autoDetected
    case screenshotWeek
    case oddWeeks
    case evenWeeks
    case everyWeek

    var id: String { rawValue }

    func title(detectedWeek: Int?) -> String {
        switch self {
        case .autoDetected: return L.t("按识别结果（自动单双周）")
        case .screenshotWeek:
            if let w = detectedWeek { return L.t("仅第 {0} 周（截图所示）", w) }
            return L.t("仅截图中的那一周")
        case .oddWeeks: return L.t("全部改为单周（1、3、5…）")
        case .evenWeeks: return L.t("全部改为双周（2、4、6…）")
        case .everyWeek: return L.t("全部改为每周都上")
        }
    }

    static let defaultRange = 1...20

    func weeks(detectedWeek: Int?, through maxWeek: Int = ImportWeekScope.defaultRange.upperBound) -> [Int] {
        let maxWeek = max(1, min(maxWeek, 30))
        switch self {
        case .autoDetected:
            return [] // 不覆盖，由 applyWeekScope 跳过
        case .screenshotWeek:
            if let w = detectedWeek, (1...30).contains(w) { return [w] }
            return []
        case .oddWeeks:
            return Array(stride(from: 1, through: maxWeek, by: 2))
        case .evenWeeks:
            return Array(stride(from: 2, through: maxWeek, by: 2))
        case .everyWeek:
            return []
        }
    }

    /// 格子里已识别出周次/单双周时，默认保留自动结果；否则若截图有「第 N 周」则只写该周。
    static func defaultScope(detectedWeek: Int?, hasPerCourseWeeks: Bool = false) -> ImportWeekScope {
        if hasPerCourseWeeks { return .autoDetected }
        return detectedWeek == nil ? .everyWeek : .screenshotWeek
    }
}

enum ScheduleQuery {
    static func occurrences(of courses: [CourseSnapshot], from: Date, to: Date, semesterStart: Date) -> [ClassOccurrence] {
        let cal = SemesterCalendar.calendar
        var result: [ClassOccurrence] = []
        var day = cal.startOfDay(for: from)
        while day <= to {
            let weekday = SemesterCalendar.weekday(of: day)
            let week = SemesterCalendar.weekNumber(of: day, semesterStart: semesterStart)
            if week >= 1 {
                for course in courses where course.weekday == weekday && course.occurs(inWeek: week) {
                    guard course.startMinutes >= 0, course.endMinutes < 1440, course.endMinutes > course.startMinutes else { continue }
                    let start = SemesterCalendar.date(on: day, minutes: course.startMinutes)
                    let end = SemesterCalendar.date(on: day, minutes: course.endMinutes)
                    if end > start && end > from && start <= to {
                        result.append(ClassOccurrence(course: course, start: start, end: end, week: week))
                    }
                }
            }
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return result.sorted { $0.start < $1.start }
    }

    static func day(_ date: Date, courses: [CourseSnapshot], semesterStart: Date) -> [ClassOccurrence] {
        let cal = SemesterCalendar.calendar
        let start = cal.startOfDay(for: date)
        let end = SemesterCalendar.nextDay(after: start).addingTimeInterval(-1)
        return occurrences(of: courses, from: start, to: end, semesterStart: semesterStart)
    }

    static func reminders(courses: [CourseSnapshot], semesterStart: Date, now: Date, leadMinutes: Int)
        -> [(occurrence: ClassOccurrence, fire: Date)] {
        let limit = SemesterCalendar.calendar.date(byAdding: .day, value: 7, to: now) ?? now
        let lead = TimeInterval(leadMinutes) * 60
        let classes = occurrences(of: courses, from: now, to: limit, semesterStart: semesterStart)
        return Array(classes.lazy.compactMap { occurrence -> (ClassOccurrence, Date)? in
            let fire = occurrence.start.addingTimeInterval(-lead)
            return fire > now ? (occurrence, fire) : nil
        }.prefix(60))
    }

    /// Accept a reminder or live countdown only while its original slot
    /// still exists in the current timetable and teaching week.
    static func scheduledClass(course: CourseSnapshot, start: Date, semesterStart: Date, now: Date = .now) -> ClassOccurrence? {
        day(start, courses: [course], semesterStart: semesterStart).first { $0.start == start && $0.end > now }
    }

    /// Prefer a class in session over either neighbour's tolerance window.
    /// During a break, use the nearer bell, keeping the earlier class on a tie.
    static func classForPhoto(at date: Date, in occurrences: [ClassOccurrence], tolerance: TimeInterval) -> ClassOccurrence? {
        var best: ClassOccurrence?
        var distance = TimeInterval.infinity
        for item in occurrences {
            if item.isOngoing(at: date) { return item }
            let gap = max(item.start.timeIntervalSince(date), date.timeIntervalSince(item.end))
            if gap <= tolerance && gap < distance {
                best = item
                distance = gap
            }
        }
        return best
    }

    /// 正在上的课，或之后最近的一节课。
    static func current(courses: [CourseSnapshot], semesterStart: Date, now: Date = .now, horizon: TimeInterval = 7 * 86_400) -> ClassOccurrence? {
        occurrences(of: courses, from: now, to: now.addingTimeInterval(horizon), semesterStart: semesterStart)
            .first { $0.end > now }
    }
}

/// The notification center can finish an add after its caller is cancelled.
/// Finish that outstanding call before applying the newest snapshot.
@MainActor
final class ScheduleUpdateQueue {
    private var current: Task<Void, Never>?

    func replace(with operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = current
        previous?.cancel()
        let update = Task { @MainActor in
            await previous?.value
            guard !Task.isCancelled else { return }
            await operation()
        }
        current = update
        return update
    }
}

enum WeeksParser {
    // A printed range is distinct from the selected occurrences. For example,
    // weeks 3–12 odd end at 11, but the last available even week is still 12.
    static func normalized(_ text: String) -> String {
        var value = text.folding(options: .widthInsensitive, locale: nil)
            .replacingOccurrences(of: "週", with: "周")
            .replacingOccurrences(of: "單", with: "单")
            .replacingOccurrences(of: "雙", with: "双")
            .replacingOccurrences(of: "毎", with: "每")
            .replacingOccurrences(of: #"[–—−‒‐‑～〜~至到]"#, with: "-", options: .regularExpression)
        // Some tables repeat the week unit and ordinal at both ends, e.g.
        // 第3週～第12週. Keep the range intact before extracting its numbers.
        if value.contains("-") {
            value = value.replacingOccurrences(of: #"(?<=\d)\s*周?\s*-\s*第?\s*(?=\d)"#,
                                               with: "-", options: .regularExpression)
        }
        if value.contains("周") && (value.contains("・") || value.contains("·")) {
            value = value.replacingOccurrences(of: #"(?<=[0-9周])\s*[・·]\s*(?=第?\d)"#,
                                               with: ",", options: .regularExpression)
        }
        return value
    }

    static func printedRange(in text: String) -> ClosedRange<Int>? {
        let value = normalized(text).filter { !$0.isWhitespace }
        let pattern = #"(?<![\d,:、])([0-9]{1,2})-([0-9]{1,2})(?![\d,:、])"#
        guard let found = value.range(of: pattern, options: .regularExpression),
              !value.contains(where: { ",、;".contains($0) }) else { return nil }
        let pair = value[found].split(separator: "-").compactMap { Int($0) }
        guard pair.count == 2, pair[0] >= 1, pair[1] <= 30, pair[0] <= pair[1] else { return nil }
        return pair[0]...pair[1]
    }

    // A separator after a complete rule starts an independent clause.
    // In "1,3,5周" all commas are part of the same numeric list.
    private static func clauses(_ text: String) -> [String]? {
        guard text.contains(where: { ",、;".contains($0) }),
              text.contains("单") || text.contains("双") || text.contains("每") else { return nil }
        let tagged = text.filter { !$0.isWhitespace }
            .replacingOccurrences(of: #"(?<=[周单双每)])[,、;](?=第?[0-9])"#, with: "|", options: .regularExpression)
        guard tagged.contains("|"), !text.contains("|") else { return nil }
        return tagged.components(separatedBy: "|")
    }

    static func customSelection(_ text: String) -> (weeks: [Int], range: ClosedRange<Int>?)? {
        // In a hand-entered list, a space between two numbers is a
        // separator. "1 3" must not silently turn into week thirteen.
        let compact = normalized(text)
            .replacingOccurrences(of: #"(?<=[0-9周])\s+(?=第?[0-9])"#, with: ",", options: .regularExpression)
            .filter { !$0.isWhitespace }
        if compact.isEmpty || compact == "每周" { return ([], nil) }
        if compact == "单周" || compact == "双周" {
            return (parse(compact), ImportWeekScope.defaultRange)
        }
        if let groups = clauses(compact) {
            var selected = Set<Int>()
            for group in groups {
                guard let part = customSelection(group), !part.weeks.isEmpty else { return nil }
                selected.formUnion(part.weeks)
            }
            return (selected.sorted(), nil)
        }
        let value = compact.replacingOccurrences(of: "、", with: ",").replacingOccurrences(of: ";", with: ",")
        guard value.range(of: #"^第?\d{1,2}(?:-\d{1,2})?周?(?:,第?\d{1,2}(?:-\d{1,2})?周?)*(?:\([单双每]周?\)|[单双每]周?)?$"#,
                          options: .regularExpression) != nil else { return nil }
        let numbers = value.split { !$0.isNumber }.compactMap { Int($0) }
        guard numbers.allSatisfy({ (1...30).contains($0) }) else { return nil }
        for group in value.split(separator: ",") where group.contains("-") {
            guard printedRange(in: String(group)) != nil else { return nil }
        }
        let weeks = parse(value)
        guard !weeks.isEmpty else { return nil }
        return (weeks, printedRange(in: value))
    }

    static func alternating(odd: Bool, in bounds: ClosedRange<Int>) -> [Int] {
        bounds.filter { $0.isMultiple(of: 2) != odd }
    }

    /// A user can switch parity without losing either endpoint of a printed range.
    /// Explicit lists remain unchanged until the user chooses a different rule.
    static func selectionRange(_ weeks: [Int], printed: ClosedRange<Int>?) -> ClosedRange<Int> {
        if let printed { return printed }
        if let first = weeks.min(), let last = weeks.max(), first < last { return first...last }
        return ImportWeekScope.defaultRange
    }

    static func display(_ weeks: [Int], range: ClosedRange<Int>?) -> String {
        if weeks.isEmpty { return L.t("每周") }
        if let range, range.count > 1 {
            let title = L.t("第 {0} 周", "\(range.lowerBound)–\(range.upperBound)")
            if weeks == Array(range) { return title }
            for odd in [true, false] where weeks == alternating(odd: odd, in: range) {
                return title + " · " + L.t(odd ? "单周" : "双周")
            }
        }
        // Lists such as 3,6,9,12 are not continuous or alternating ranges.
        return weeks.map(String.init).joined(separator: ", ")
    }

    /// 解析 "1-16周"、"1-8,10-16"、"1-16(单)"、"3,5,7周"、"第1-16周（每周）" 等。
    /// 空数组表示每周；单/双周会过滤奇偶。
    static func parse(_ text: String) -> [Int] {
        let raw = normalized(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if let groups = clauses(raw) {
            return Set(groups.flatMap { parse($0) }).sorted()
        }
        // 纯「每周」/「第1-16周（每周）」里的每周 → 有数字则取范围且不筛单双；仅「每周」→ 空
        let compact = raw.replacingOccurrences(of: #"[()\s]"#, with: "", options: .regularExpression)
        if compact == "每周" { return [] }
        // 仅整行单双周标签沿用导入页的学期上限。兼容 format 输出和编辑框去掉「周」后的「单(至19)」。
        if compact.range(of: #"^[单双](?:周|周?-[0-9]{1,2}周?)$"#, options: .regularExpression) != nil {
            let scope: ImportWeekScope = compact.hasPrefix("单") ? .oddWeeks : .evenWeeks
            if let last = Int(compact.filter(\.isNumber)) {
                guard (1...30).contains(last) else { return [] }
                return scope.weeks(detectedWeek: nil, through: last)
            }
            return scope.weeks(detectedWeek: nil)
        }

        var t = raw.replacingOccurrences(of: "、", with: ",")
        // 「每周」标记不参与单双判断
        let hasEvery = t.contains("每周")
        let oddOnly = !hasEvery && t.contains("单")
        let evenOnly = !hasEvery && t.contains("双")
        t = t.replacingOccurrences(of: "[^0-9,\\-]", with: " ", options: .regularExpression)
        var weeks = Set<Int>()
        for token in t.split(whereSeparator: { $0 == "," || $0 == " " }) {
            let bounds = token.split(separator: "-").compactMap { Int($0) }
            if bounds.count == 2, bounds[0] >= 1, bounds[0] <= bounds[1], bounds[1] <= 30 {
                weeks.formUnion(bounds[0]...bounds[1])
            } else if bounds.count == 1, bounds[0] >= 1, bounds[0] <= 30 {
                weeks.insert(bounds[0])
            }
        }
        if oddOnly { weeks = weeks.filter { $0 % 2 == 1 } }
        if evenOnly { weeks = weeks.filter { $0 % 2 == 0 } }
        return weeks.sorted()
    }

    static func format(_ weeks: [Int]) -> String {
        guard !weeks.isEmpty else { return "每周" }
        if weeks.count == 1 { return "第\(weeks[0])周" }
        let odd = weeks.allSatisfy { $0 % 2 == 1 }
        let even = weeks.allSatisfy { $0 % 2 == 0 }
        let maxWeek = weeks.max() ?? 0
        if odd, weeks == Array(stride(from: 1, through: maxWeek, by: 2)) { return "单周(至\(maxWeek))" }
        if even, weeks == Array(stride(from: 2, through: maxWeek, by: 2)) { return "双周(至\(maxWeek))" }
        var ranges: [String] = []
        var start = weeks[0], prev = weeks[0]
        for w in weeks.dropFirst() + [Int.max] {
            if w == prev + 1 { prev = w; continue }
            ranges.append(start == prev ? "\(start)" : "\(start)-\(prev)")
            start = w; prev = w
        }
        return ranges.joined(separator: ",") + "周"
    }
}

/// iPhone 发给 Apple Watch / 小组件的完整数据包。
struct SchedulePayload: Codable {
    var courses: [CourseSnapshot]
    var semesterStart: Date
    var slots: [PeriodSlot]
}
