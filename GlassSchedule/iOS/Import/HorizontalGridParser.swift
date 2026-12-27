import Foundation
import CoreGraphics

/// 处理「星期在左侧、节次/时间在顶部」的横向课表。
/// 与 GridHeuristicParser 的星期列模式分离，避免用列边界解释行式布局。
enum HorizontalGridParser {
    private struct DayRow {
        var weekday: Int
        var y: CGFloat
        var band: ClosedRange<CGFloat>
    }

    struct ExplicitGridScan {
        var drafts: [CourseDraft]
        var hasUnlabeledCells: Bool
    }

    private struct TimeHeader {
        var periods: (Int, Int)?
        var times: (Int, Int)?

        func follows(_ previous: Self) -> Bool {
            if let times, let before = previous.times { return times.0 >= before.1 }
            if let periods, let before = previous.periods { return periods.0 > before.1 }
            return true
        }
    }

    private struct Column {
        var x: CGFloat
        var band: ClosedRange<CGFloat>
        var periods: (Int, Int)?
        var times: (Int, Int)?
    }

    static func parse(_ items: [TextItem], slots: [PeriodSlot]) -> [CourseDraft] {
        var result: [CourseDraft] = []
        for page in Set(items.map(\.page)).sorted() {
            let pageItems = OCRCleanup.dedupeItems(items.filter { $0.page == page })
            result += parsePage(pageItems, slots: slots)
        }
        return deduplicate(result)
    }

    /// With both axes explicitly labeled, assign tokens to a weekday/period
    /// intersection before reading text. The same cell parser handles either orientation.
    /// Return nil for ambiguous axes so the existing sparse/list fallbacks can run.
    static func parseExplicitGrid(_ items: [TextItem], slots: [PeriodSlot]) -> ExplicitGridScan? {
        let pages = Set(items.map(\.page)).sorted()
        guard !pages.isEmpty else { return nil }
        var drafts: [CourseDraft] = []
        var hasUnlabeledCells = false
        for page in pages {
            guard let result = explicitPage(OCRCleanup.dedupeItems(items.filter { $0.page == page }), slots: slots)
            else { return nil }
            drafts += result.drafts
            hasUnlabeledCells = hasUnlabeledCells || result.hasUnlabeledCells
        }
        return ExplicitGridScan(drafts: deduplicate(drafts), hasUnlabeledCells: hasUnlabeledCells)
    }

    private static func explicitPage(_ items: [TextItem], slots: [PeriodSlot]) -> ExplicitGridScan? {
        func trim(_ item: TextItem) -> String { item.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        func day(_ item: TextItem) -> Int? { explicitDayLabel(trim(item)) }
        func period(_ item: TextItem) -> TimeHeader? {
            let text = trim(item)
            if text.hasPrefix("第") || text.hasSuffix("节") || text.hasSuffix("節") {
                return parsePeriodRange(text.replacingOccurrences(of: "節", with: "节"))
                    .map { TimeHeader(periods: $0) }
            }
            return mappedClockHeader(text, slots: slots)
        }
        let days = items.compactMap { item in day(item).map { ($0, item) } }
        var periods = items.compactMap { item in period(item).map { ($0, item) } }
        // A two-line bell label is one header. Never replace a printed range
        // with the nearest default or treat its clock line as another row.
        let numbers = periods.filter { $0.0.times == nil }
        let clocks = periods.filter { $0.0.times != nil }
        if numbers.count >= 2, clocks.count == numbers.count,
           let minDay = days.map({ $0.1.rect.midX }).min(),
           periods.allSatisfy({ $0.1.rect.midX < minDay }) {
            let ordered = numbers.sorted { $0.1.rect.midY < $1.1.rect.midY }
            let timed = clocks.sorted { $0.1.rect.midY < $1.1.rect.midY }
            let pitch = zip(ordered, ordered.dropFirst()).map { $1.1.rect.midY - $0.1.rect.midY }.min() ?? 0
            let pairs = Array(zip(ordered, timed))
            if pitch > 0, pairs.allSatisfy({ number, clock in
                abs(number.1.rect.midY - clock.1.rect.midY) < pitch * 0.45 &&
                abs(number.1.rect.midX - clock.1.rect.midX) < 0.05
            }) {
                periods = pairs.map { number, clock in
                    var anchor = number.1
                    anchor.rect = number.1.rect.union(clock.1.rect)
                    return (TimeHeader(periods: number.0.periods, times: clock.0.times), anchor)
                }
            }
        }
        guard days.count >= 2, periods.count >= 2, Set(days.map(\.0)).count == days.count else { return nil }

        func span(_ values: [CGFloat]) -> CGFloat { (values.max() ?? 0) - (values.min() ?? 0) }
        let dayX = span(days.map { $0.1.rect.midX })
        let dayY = span(days.map { $0.1.rect.midY })
        let periodX = span(periods.map { $0.1.rect.midX })
        let periodY = span(periods.map { $0.1.rect.midY })
        let daysDown = dayX < 0.055 && dayY > 0.11 && periodY < 0.055 && periodX > 0.11
        let daysAcross = dayY < 0.055 && dayX > 0.11 && periodX < 0.055 && periodY > 0.11
        guard daysDown != daysAcross else { return nil }

        func x(_ item: TextItem) -> CGFloat { item.rect.midX }
        func y(_ item: TextItem) -> CGFloat { item.rect.midY }
        let leftLabels = daysDown ? days.map(\.1) : periods.map(\.1)
        let topLabels = daysDown ? periods.map(\.1) : days.map(\.1)
        guard let left = leftLabels.map(x).max(), let top = topLabels.map(y).max(),
              let firstCol = topLabels.map(x).min(), let firstRow = leftLabels.map(y).min(),
              firstCol - left > 0.04, firstRow - top > 0.04 else { return nil }
        let byDay = days.sorted { (daysDown ? y($0.1) : x($0.1)) < (daysDown ? y($1.1) : x($1.1)) }
        let byPeriod = periods.sorted { (daysDown ? x($0.1) : y($0.1)) < (daysDown ? x($1.1) : y($1.1)) }
        // Translate Sunday to zero only for axis ordering. Persist Sunday as 7
        // regardless of which end of the week the source uses.
        let offsets = byDay.map { byDay.first?.0 == 7 && $0.0 == 7 ? 0 : $0.0 }
        guard zip(offsets, offsets.dropFirst()).allSatisfy({ $0 < $1 }) else { return nil }
        for i in 1..<byPeriod.count where !byPeriod[i].0.follows(byPeriod[i-1].0) { return nil }

        // Separate headers from the body; bounds are centered on neighboring
        // anchors, so a wrapped title remains in the original course cell.
        let xCenters = topLabels.map(x).sorted()
        let yCenters = leftLabels.map(y).sorted()
        let dayGaps = zip(offsets, offsets.dropFirst()).map { $1 - $0 }
        let periodGaps = zip(byPeriod, byPeriod.dropFirst()).map { a, b -> Int in
            guard let p = a.0.periods, let q = b.0.periods else { return 1 }
            let typicalWidth = max(1, min(p.1 - p.0 + 1, q.1 - q.0 + 1))
            return 1 + max(0, q.0 - p.1 - 1) / typicalWidth
        }
        let xGaps = daysDown ? periodGaps : dayGaps
        let yGaps = daysDown ? dayGaps : periodGaps
        func index(for value: CGFloat, in centers: [CGFloat], gaps: [Int]) -> Int? {
            let last = centers.count - 1
            func spacing(_ i: Int) -> CGFloat { (centers[i + 1] - centers[i]) / CGFloat(gaps[i]) }
            guard let best = centers.indices.min(by: { abs(centers[$0] - value) < abs(centers[$1] - value) }),
                  value >= centers[best] - spacing(max(0, best - 1)) * 0.52,
                  value <= centers[best] + spacing(min(best, last - 1)) * 0.52
            else { return nil }
            return best
        }
        var cells: [Int: [TextItem]] = [:]
        var bodyRoomKeys = Set<String>()
        var hasUnlabeledCells = false
        for item in items where x(item) > left && y(item) > top {
            if day(item) != nil || period(item) != nil { continue }
            let room = extractClassroomFragment(from: trim(item))
            if let room { bodyRoomKeys.insert(OCRCleanup.sanitizeClassroom(room.value)) }
            guard let col = index(for: x(item), in: xCenters, gaps: xGaps),
                  let row = index(for: y(item), in: yCenters, gaps: yGaps)
            else {
                if room != nil || splitInlineTeacher(trim(item)) != nil { hasUnlabeledCells = true }
                continue
            }
            cells[row * xCenters.count + col, default: []].append(item)
        }
        var result: [CourseDraft] = []
        for (key, cell) in cells.sorted(by: { $0.key < $1.key }) {
            let col = key % xCenters.count, row = key / xCenters.count
            let day = byDay[daysDown ? row : col].0
            let period = byPeriod[daysDown ? col : row].0
            let column = Column(x: xCenters[col], band: 0...1, periods: period.periods, times: period.times)
            if let draft = parseCell(cell, weekday: day, column: column, slots: slots) {
                result.append(draft)
            }
        }
        // Prefer geometry only when multiple cells independently confirm the
        // structure; don't suppress recovery on partially labeled screenshots.
        let supported = result.filter { !$0.classroom.isEmpty || !$0.teacher.isEmpty }
        let matchedRooms = Set(result.map(\.classroom)).intersection(bodyRoomKeys)
        guard supported.count >= 2, supported.count * 3 >= result.count * 2,
              hasUnlabeledCells || matchedRooms.count * 4 >= bodyRoomKeys.count * 3 else { return nil }
        return ExplicitGridScan(drafts: result, hasUnlabeledCells: hasUnlabeledCells)
    }

    static func explicitDayLabel(_ text: String) -> Int? {
        let pattern = #"^(?:(?:周|週|星期|礼拜|禮拜)\s*[一二三四五六日天]|Mon(?:day)?|Tue(?:sday)?|Wed(?:nesday)?|Thu(?:rsday)?|Fri(?:day)?|Sat(?:urday)?|Sun(?:day)?)(?:\s+\d{1,2}[/.-]\d{1,2})?$"#
        guard text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        let normalized = text.replacingOccurrences(of: "週", with: "周")
            .replacingOccurrences(of: "禮拜", with: "礼拜")
        return WeekdayName.detect(in: normalized.replacingOccurrences(of: #"\s+(?=[一二三四五六日天])"#,
            with: "", options: .regularExpression))
    }

    private static func mappedClockHeader(_ text: String, slots: [PeriodSlot]) -> TimeHeader? {
        let standalone = #"^\d{1,2}[:：]\d{2}\s*[-－–—−~～至到]\s*\d{1,2}[:：]\d{2}$"#
        guard text.range(of: standalone, options: .regularExpression) != nil,
              let time = parseTimeRange(text) else { return nil }
        let periods = PeriodTable.exactPeriods(startMinutes: time.0, endMinutes: time.1, in: slots)
        return TimeHeader(periods: periods, times: time)
    }

    /// A phone-style agenda has a weekday heading followed by vertically
    /// stacked cards. Each card starts with its own clock range, not a row in
    /// a shared grid. Use the next time/day heading as a hard boundary.
    static func parseDayCards(_ items: [TextItem], slots: [PeriodSlot]) -> [CourseDraft]? {
        let pages = Set(items.map(\.page))
        guard pages.count == 1 else { return nil }
        let clean = OCRCleanup.dedupeItems(items)
        func text(_ item: TextItem) -> String { item.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        let days = clean.compactMap { item in explicitDayLabel(text(item)).map { ($0, item) } }
            .sorted { $0.1.rect.midY < $1.1.rect.midY }
        let times = clean.compactMap { item in mappedClockHeader(text(item), slots: slots).map { ($0, item) } }
            .sorted { $0.1.rect.midY < $1.1.rect.midY }
        guard days.count >= 2, Set(days.map(\.0)).count == days.count, times.count >= 3,
              days.allSatisfy({ $0.1.rect.midX < 0.32 }),
              times.allSatisfy({ $0.1.rect.midX < 0.40 }) else { return nil }
        for i in 1..<days.count where days[i].0 <= days[i-1].0 { return nil }
        var output: [CourseDraft] = []
        // A repeated title / person / room stack in phone agendas has no
        // field labels. Require the same structure across multiple cards.
        func personLine(_ lines: [TextItem]) -> Int? {
            guard lines.count == 3, isRoomNumber(text(lines[2])),
                  lines[0].rect.midY < lines[1].rect.midY,
                  lines[1].rect.midY < lines[2].rect.midY,
                  abs(lines[0].rect.midX - lines[1].rect.midX) < 0.09 ||
                    abs(lines[0].rect.minX - lines[1].rect.minX) < 0.06 else { return nil }
            let person = text(lines[1])
            guard !OCRCleanup.isShortSubject(person),
                  person.range(of: #"^(?:[\p{Han}]{2,4}|[가-힣]{2,4}|\p{Lu}[\p{L}.'’\-]+(?:\s+(?:de |van |von |del )?\p{Lu}[\p{L}.'’\-]+){1,4})$"#,
                               options: .regularExpression) != nil else { return nil }
            return 1
        }
        var stacks = [(Int, Column, [TextItem])]()
        var timedCards = 0
        for (index, day) in days.enumerated() {
            let start = day.1.rect.maxY
            let stop = index + 1 < days.count ? days[index + 1].1.rect.minY : 1
            let candidates = times.filter { $0.1.rect.midY > start && $0.1.rect.midY < stop }
            var anchors = ArraySlice(candidates)
            var safeStop = stop
            if let reset = candidates.indices.dropFirst().first(where: { !candidates[$0].0.follows(candidates[$0 - 1].0) }) {
                // A new day's heading may be missing. Stop at the clock
                // reset rather than borrowing the previous day's weekday.
                let next = candidates[reset].1.rect
                safeStop = next.midY - max(0.006, next.height * 0.65)
                anchors = candidates.prefix(reset)
            }
            for (i, anchor) in anchors.enumerated() {
                let top = max(start, anchor.1.rect.midY - max(0.006, anchor.1.rect.height * 0.65))
                let bottom = i + 1 < anchors.count
                    ? anchors[i+1].1.rect.midY - max(0.006, anchors[i+1].1.rect.height * 0.65) : safeStop
                let tokens = clean.filter {
                    $0.rect.midY >= top && $0.rect.midY < bottom && $0 != anchor.1
                }
                timedCards += 1
                let column = Column(x: 0.5, band: 0...1, periods: anchor.0.periods, times: anchor.0.times)
                stacks.append((day.0,column,tokens.sorted { $0.rect.midY < $1.rect.midY }))
            }
        }
        let matches = stacks.filter { personLine($0.2) != nil }.count
        let repeated = matches >= 3 && matches * 4 >= stacks.count * 3
        for (weekday,column,lines) in stacks {
            var tokens = lines
            if repeated, let i = personLine(lines) {
                tokens[i].text = "教师:" + text(lines[i])
            }
            if let draft = parseCell(tokens, weekday: weekday, column: column, slots: slots),
               !draft.classroom.isEmpty || !draft.teacher.isEmpty {
                output.append(draft)
            }
        }
        guard Set(output.map(\.weekday)).count >= 2, output.count >= 3,
              output.count * 4 >= timedCards * 3 else { return nil }
        return deduplicate(output)
    }

    private static func parsePage(_ items: [TextItem], slots: [PeriodSlot]) -> [CourseDraft] {
        guard items.count >= 4 else { return [] }
        let dayItems = items.compactMap { item -> (Int, TextItem)? in
            let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count <= 10 else { return nil }
            let day = WeekdayName.detect(in: text, allowBare: false)
                ?? (text.count == 1 ? WeekdayName.detect(in: text, allowBare: true) : nil)
            guard let day else { return nil }
            return (day, item)
        }
        guard dayItems.count >= 2 else { return [] }

        let sortedDayY = dayItems.map { $0.1.rect.midY }.sorted()
        let ySpread = (sortedDayY.last ?? 0) - (sortedDayY.first ?? 0)
        let xSpread = (dayItems.map { $0.1.rect.midX }.max() ?? 0)
            - (dayItems.map { $0.1.rect.midX }.min() ?? 0)
        // 纵向星期列通常同一水平线；只有星期标签沿 Y 轴分散时才判定为横向布局。
        guard ySpread >= 0.14, xSpread <= 0.22 else { return [] }

        let anchors = collapseDayAnchors(dayItems)
        guard anchors.count >= 2 else { return [] }
        let rows = makeDayRows(anchors)
        guard rows.count >= 2 else { return [] }

        let headerBottom = rows.map { $0.band.lowerBound }.min() ?? 0
        let bodyItems = items.filter { item in
            !isDayLabel(item.text)
                && parsePeriodRange(item.text) == nil
                && parseTimeRange(item.text) == nil
                && item.rect.midY >= headerBottom - 0.015
        }
        guard !bodyItems.isEmpty else { return [] }

        let columns = detectColumns(items: items, bodyItems: bodyItems, firstDayY: anchors.map(\.y).min() ?? 0,
                                    slots: slots)
        guard !columns.isEmpty else { return [] }

        var drafts: [CourseDraft] = []
        for row in rows {
            for column in columns {
                let cell = bodyItems.filter {
                    row.band.contains($0.rect.midY) && column.band.contains($0.rect.midX)
                }
                guard !cell.isEmpty,
                      let draft = parseCell(cell, weekday: row.weekday, column: column, slots: slots) else {
                    continue
                }
                drafts.append(draft)
            }
        }
        return deduplicate(drafts)
    }

    private static func collapseDayAnchors(_ items: [(Int, TextItem)]) -> [(weekday: Int, y: CGFloat, x: CGFloat)] {
        let sorted = items.sorted { $0.1.rect.midY < $1.1.rect.midY }
        var groups: [[(Int, TextItem)]] = []
        for entry in sorted {
            if let last = groups.last?.last,
               abs(last.1.rect.midY - entry.1.rect.midY) < 0.035 {
                groups[groups.count - 1].append(entry)
            } else {
                groups.append([entry])
            }
        }
        return groups.compactMap { group in
            guard let first = group.first else { return nil }
            // 同一行重复识别出星期标签时，只保留最可信的首个标签。
            let y = group.map { $0.1.rect.midY }.reduce(0, +) / CGFloat(group.count)
            let x = group.map { $0.1.rect.midX }.reduce(0, +) / CGFloat(group.count)
            return (first.0, y, x)
        }.sorted { $0.y < $1.y }
    }

    private static func makeDayRows(_ anchors: [(weekday: Int, y: CGFloat, x: CGFloat)]) -> [DayRow] {
        let sorted = anchors.sorted { $0.y < $1.y }
        return sorted.enumerated().map { index, anchor in
            let previousGap = index > 0 ? anchor.y - sorted[index - 1].y
                : (sorted.count > 1 ? sorted[1].y - anchor.y : 0.12)
            let nextGap = index + 1 < sorted.count ? sorted[index + 1].y - anchor.y : previousGap
            let top = index == 0 ? max(0, anchor.y - previousGap * 0.48)
                : (sorted[index - 1].y + anchor.y) / 2
            let bottom = index + 1 == sorted.count ? min(1, anchor.y + nextGap * 0.48)
                : (anchor.y + sorted[index + 1].y) / 2
            return DayRow(weekday: anchor.weekday, y: anchor.y, band: top...bottom)
        }
    }

    private static func detectColumns(items: [TextItem], bodyItems: [TextItem],
                                      firstDayY: CGFloat, slots: [PeriodSlot]) -> [Column] {
        // 优先识别位于星期行上方的节次/时间表头。
        var anchors: [(x: CGFloat, periods: (Int, Int)?, times: (Int, Int)?)] = []
        for item in items where item.rect.midY < firstDayY - 0.025 && item.rect.midX > 0.12 {
            let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let period = parsePeriodRange(text) {
                anchors.append((item.rect.midX, period, nil))
            } else if let time = parseTimeRange(text) {
                let mapped = PeriodTable.exactPeriods(startMinutes: time.0, endMinutes: time.1, in: slots)
                anchors.append((item.rect.midX, mapped, time))
            }
        }
        anchors = mergeAnchors(anchors)
        if anchors.count >= 2 {
            let sorted = anchors.sorted { $0.x < $1.x }
            return sorted.enumerated().map { index, anchor in
                let left = index == 0 ? max(0, anchor.x - (sorted[1].x - anchor.x) * 0.48)
                    : (sorted[index - 1].x + anchor.x) / 2
                let right = index == sorted.count - 1
                    ? min(1, anchor.x + (anchor.x - sorted[index - 1].x) * 0.48)
                    : (anchor.x + sorted[index + 1].x) / 2
                return Column(x: anchor.x, band: left...right, periods: anchor.periods, times: anchor.times)
            }
        }

        // 无节次表头时，按课程文字的横向中心聚类；只定位课程所在列，不臆造节次。
        let centers = bodyItems.map { $0.rect.midX }.sorted()
        var clusters: [[CGFloat]] = []
        for center in centers {
            if let last = clusters.indices.last,
               abs(center - clusters[last].reduce(0, +) / CGFloat(clusters[last].count)) <= 0.085 {
                clusters[last].append(center)
            } else {
                clusters.append([center])
            }
        }
        let inferred = clusters.map { $0.reduce(0, +) / CGFloat($0.count) }.sorted()
        guard inferred.count >= 2 else { return [] }
        return inferred.enumerated().map { index, center in
            let left = index == 0 ? max(0, center - (inferred[1] - center) * 0.48)
                : (inferred[index - 1] + center) / 2
            let right = index == inferred.count - 1
                ? min(1, center + (center - inferred[index - 1]) * 0.48)
                : (center + inferred[index + 1]) / 2
            return Column(x: center, band: left...right, periods: nil, times: nil)
        }
    }

    private static func mergeAnchors(
        _ values: [(x: CGFloat, periods: (Int, Int)?, times: (Int, Int)?)]
    ) -> [(x: CGFloat, periods: (Int, Int)?, times: (Int, Int)?)] {
        let sorted = values.sorted { $0.x < $1.x }
        var result: [(x: CGFloat, periods: (Int, Int)?, times: (Int, Int)?)] = []
        for value in sorted {
            if let last = result.last, abs(last.x - value.x) < 0.035 {
                result[result.count - 1] = (
                    x: (last.x + value.x) / 2,
                    periods: last.periods ?? value.periods,
                    times: last.times ?? value.times
                )
            } else {
                result.append(value)
            }
        }
        return result
    }

    private static func parseCell(_ items: [TextItem], weekday: Int, column: Column,
                                  slots: [PeriodSlot]) -> CourseDraft? {
        let ordered = items.sorted {
            if abs($0.rect.midY - $1.rect.midY) > 0.006 { return $0.rect.midY < $1.rect.midY }
            return $0.rect.minX < $1.rect.minX
        }.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        // Different glyph positions may legitimately contain the same character
        // (计量与计价). Assemble vertical runs before deduplicating full lines.
        var assembled: [String] = []
        var glyphs = ""
        for line in ordered {
            if line.range(of: #"^\p{Han}$"#, options: .regularExpression) != nil {
                glyphs += line
            } else {
                if !glyphs.isEmpty { assembled.append(glyphs); glyphs = "" }
                assembled.append(line)
            }
        }
        if !glyphs.isEmpty { assembled.append(glyphs) }
        let lines = OCRCleanup.dedupeLines(assembled)
        guard !lines.isEmpty else { return nil }

        var weekLines = [String]()
        var teacher = ""
        var classroom = ""
        var nameParts: [String] = []
        var time = column.times

        // An explicitly labeled teacher is stronger evidence than a short
        // Han-character line. Short preceding lines can be a wrapped title.
        let hasExplicitTeacher = lines.contains { splitInlineTeacher($0) != nil }
        var skipNextRoomNumber = false
        for (lineIndex, raw) in lines.enumerated() {
            var line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if skipNextRoomNumber {
                skipNextRoomNumber = false
                continue
            }
            guard !line.isEmpty, !isDayLabel(line) else { continue }

            // A field label is metadata, even when Vision leaves it attached
            // to a room code or splits it into a separate observation.
            let roomValue = line.replacingOccurrences(
                of: #"^(?:上课地点|上課地點|教室|地点|地點|课室|課室)\s*[:：]\s*"#,
                with: "", options: .regularExpression)
            if roomValue != line {
                if classroom.isEmpty && !roomValue.isEmpty && splitInlineTeacher(roomValue) == nil
                    && !roomValue.contains("周") {
                    classroom = roomValue
                    continue
                }
                line = roomValue
                if line.isEmpty { continue }
            }
            // OCR 有时把「教一楼 302」拆成两个独立文本框。
            if isBuildingOnly(line), lineIndex + 1 < lines.count, isRoomNumber(lines[lineIndex + 1]) {
                if classroom.isEmpty { classroom = line + " " + lines[lineIndex + 1] }
                skipNextRoomNumber = true
                continue
            }
            if let range = parseTimeRange(line) {
                time = time ?? range
                continue
            }
            let label = WeeksParser.normalized(line)
            if label.contains("周") && (label.contains(where: \.isNumber)
                || label.contains("单周") || label.contains("双周") || label.contains("每周"))
                || label.range(of: #"^\s*\([单双]\)\s*$"#, options: .regularExpression) != nil {
                weekLines.append(label)
                continue
            }
            if isRoomNumber(line) {
                if classroom.isEmpty { classroom = line }
                continue
            }

            // A separate @ room line is metadata, including when OCR
            // inserts whitespace or leaves the marker attached to the title.
            if let marker = line.lastIndex(where: { $0 == "@" || $0 == "＠" }) {
                let code = line[line.index(after: marker)...].trimmingCharacters(in: .whitespaces)
                if code.range(of: #"^[A-Za-z]?-?\d{3,5}$"#, options: .regularExpression) != nil {
                    if classroom.isEmpty { classroom = code }
                    line = line[..<marker].trimmingCharacters(in: .whitespaces)
                    if line.isEmpty { continue }
                }
            }
            // 先从混合行中抽出教室，再处理剩余的课名/教师文字。
            if let room = extractClassroomFragment(from: line) {
                if classroom.isEmpty { classroom = room.value }
                line = (line as NSString).replacingCharacters(in: room.range, with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if line.isEmpty { continue }
            }

            if let split = splitInlineTeacher(line) {
                if !split.course.isEmpty { nameParts.append(split.course) }
                if teacher.isEmpty { teacher = split.teacher }
                continue
            }
            if line.hasSuffix("老师") || line.hasSuffix("教授") {
                let value = line.replacingOccurrences(of: #"(?:老师|教授)$"#, with: "", options: .regularExpression)
                if let split = peelTrailingTeacher(from: value) {
                    nameParts.append(split.name)
                    if teacher.isEmpty { teacher = split.teacher }
                } else if OCRCleanup.looksLikePersonNameOnly(value) || value.count == 1 {
                    if teacher.isEmpty { teacher = value }
                } else {
                    nameParts.append(value)
                }
                continue
            }
            if ScheduleJunk.isNonCourseText(line) { continue }
            if !hasExplicitTeacher && OCRCleanup.looksLikePersonNameOnly(line) {
                if teacher.isEmpty { teacher = line }
                continue
            }
            nameParts.append(line)
        }

        let words = nameParts.joined(separator: " ")
        let preserveWords = words.range(of: #"[\p{Latin}\p{Hangul}]"#, options: .regularExpression) != nil
        var name = OCRCleanup.sanitizeCourseName(preserveWords ? words : OCRTextJoiner.join(nameParts))
        name = name.replacingOccurrences(of: #"@.+$"#, with: "", options: .regularExpression)
        if teacher.isEmpty, let split = peelTrailingTeacher(from: name) {
            name = split.name
            teacher = split.teacher
        }
        teacher = OCRCleanup.sanitizeTeacher(teacher)
        classroom = OCRCleanup.sanitizeClassroom(classroom)
        guard name.count >= 2, !OCRCleanup.isBogusCourseName(name),
              !ScheduleJunk.isNonCourseText(name) else { return nil }

        let weekText = weekLines.joined(separator: " ")
        var draft = CourseDraft(name: name, classroom: classroom, teacher: teacher,
                                weekday: weekday, weeks: WeeksParser.parse(weekText),
                                weekRange: WeeksParser.printedRange(in: weekText))
        if let periods = column.periods {
            draft.startPeriod = periods.0
            draft.endPeriod = periods.1
        }
        if let time {
            draft.startMinutes = time.0
            draft.endMinutes = time.1
        }
        draft.complete(with: slots, preferPeriods: column.periods != nil)
        return draft.isValid ? draft : nil
    }

    static func parsePeriodRange(_ text: String) -> (Int, Int)? {
        let pattern = #"^(?:第\s*)?(\d{1,2})\s*(?:[-－–—−~～至到]\s*(\d{1,2}))?\s*节?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let a = Range(match.range(at: 1), in: text),
              let start = Int(text[a]), (1...20).contains(start) else { return nil }
        let end: Int
        if match.range(at: 2).location != NSNotFound, let b = Range(match.range(at: 2), in: text) {
            end = Int(text[b]) ?? start
        } else {
            end = start
        }
        guard end >= start, end <= 20 else { return nil }
        return (start, end)
    }

    static func parseTimeRange(_ text: String) -> (Int, Int)? {
        let pattern = #"(\d{1,2})[:：](\d{2})\s*[-－–—−~～至到]\s*(\d{1,2})[:：](\d{2})"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges == 5 else { return nil }
        let values = (1...4).compactMap { index -> Int? in
            guard let range = Range(match.range(at: index), in: text) else { return nil }
            return Int(text[range])
        }
        guard values.count == 4, values[0] < 24, values[2] < 24,
              values[1] < 60, values[3] < 60 else { return nil }
        let start = values[0] * 60 + values[1]
        let end = values[2] * 60 + values[3]
        return end > start ? (start, end) : nil
    }

    private static func extractClassroomFragment(from text: String) -> (value: String, range: NSRange)? {
        let pattern = #"(?:[东南西北]?[\p{Han}]{1,8}(?:楼|馆|机房|教室|实验室)[\p{Han}A-Za-z0-9\-－—]*\s*[A-Za-z]?\-?\d{2,5})|(?:\b[A-Za-z]\-?\d{2,4}\b)|(?:\b\d{3,5}室\b)|(?:体育馆|操场|田径场)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return nil }
        return (String(text[range]), match.range)
    }

    static func splitInlineTeacher(_ text: String) -> (course: String, teacher: String)? {
        let pattern = #"^(.*?)(?:任课教师|授课教师|任課教師|授課教師|教师|教師|老師|老师|授课)\s*[:：]\s*(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let courseRange = Range(match.range(at: 1), in: text),
              let teacherRange = Range(match.range(at: 2), in: text) else { return nil }
        return (
            String(text[courseRange]).trimmingCharacters(in: .whitespacesAndNewlines),
            String(text[teacherRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private static func peelTrailingTeacher(from raw: String) -> (name: String, teacher: String)? {
        let characters = Array(raw)
        for length in [3, 2] where characters.count > length + 2 {
            let suffix = String(characters.suffix(length))
            let prefix = String(characters.dropLast(length))
            if OCRCleanup.looksLikePersonNameOnly(suffix), prefix.count >= 3 {
                return (prefix, suffix)
            }
        }
        return nil
    }

    private static func isBuildingOnly(_ text: String) -> Bool {
        text.range(of: #"^[东南西北]?[\p{Han}A-Za-z0-9]{1,10}(?:楼|馆|教|室|区|院|中心)$"#,
                   options: .regularExpression) != nil
    }

    private static func isRoomNumber(_ text: String) -> Bool {
        text.range(of: #"^[A-Za-z]?\-?\d{2,5}[A-Za-z]?$"#, options: .regularExpression) != nil
    }

    private static func isClassroom(_ text: String) -> Bool {
        text.range(of: #"(?:[东南西北]?[\p{Han}]{1,8}(?:楼|馆|机房|教室|实验室)[\p{Han}A-Za-z0-9\-－—]*\s*[A-Za-z]?\-?\d{2,5})|(?:\b[A-Za-z]\-?\d{2,4}\b)|(?:\b\d{3,5}室\b)|体育馆|操场|田径场"#,
                   options: .regularExpression) != nil
    }

    private static func isDayLabel(_ text: String) -> Bool {
        guard text.count <= 10 else { return false }
        return WeekdayName.detect(in: text, allowBare: false) != nil
            || (text.count == 1 && WeekdayName.detect(in: text, allowBare: true) != nil)
    }

    private static func deduplicate(_ drafts: [CourseDraft]) -> [CourseDraft] {
        var seen = Set<String>()
        return drafts.filter { seen.insert($0.dedupeKey).inserted }
            .sorted { ($0.weekday, $0.startPeriod, $0.startMinutes) < ($1.weekday, $1.startPeriod, $1.startMinutes) }
    }
}
