import CoreGraphics
import Foundation

/// Printed tables with a clock and week labels in each row. Choose the layout
/// from the headings before any unrelated OCR observations are discarded.
enum PrintedTimetable {
    static func extract(_ image: CGImage, seed: [TextItem]) async throws -> ExtractedDocument? {
        guard seed.count >= 14 else { return nil }
        let text = seed.map(\.text).joined(separator: "\n")
        let days = seed.filter { HorizontalGridParser.explicitDayLabel($0.text) != nil }
        if days.count >= 3, text.contains("节") || text.contains("節"),
           text.range(of: #"\d\s*[-–~]\s*\d{1,2}\s*[周週]"#, options: .regularExpression) != nil,
           let grid = SchoolRules(image),
           let result = try await periodGrid(image, grid: grid, seed: seed) {
            return result
        }
        if days.filter({ $0.rect.midX < 0.18 }).count >= 3,
           seed.filter({ tick($0) != nil }).count >= 9,
           text.range(of: #"[每毎第单双單雙].{0,18}[周週]"#, options: .regularExpression) != nil,
           let grid = SchoolRules(image) {
            let full = try await focused(image, seed: seed)
            if let timeline = timeBands(full, grid: grid) { return timeline }
        }
        if isDailyList(seed) { return completeDailyList(seed) }
        return nil
    }

    // Repeated column titles below separate weekday headings describe a
    // vertical list. Searching its top strip for a horizontal bank of
    // weekdays in several languages cannot recover a missing data cell.
    static func isDailyList(_ items: [TextItem]) -> Bool {
        guard items.filter({ $0.text == "周次" || $0.text == "週次" }).count >= 2 else { return false }
        return items.filter(isDaySection).count >= 2
    }

    private static func isDaySection(_ item: TextItem) -> Bool {
        item.text.range(of: #"^[一二三四五六日天]、\s*星期[一二三四五六日天]"#,
                        options: .regularExpression) != nil
    }

    static func completeDailyList(_ items: [TextItem]) -> ExtractedDocument? {
        // Never let a missing heading transfer the next day's courses to the
        // preceding day. Require each section and all of its printed fields.
        let rows = LayoutRows.group(items)
        var hasDay = false
        var sections = 0
        var count = 0
        for row in rows {
            if row.contains(where: { $0.text == "周次" || $0.text == "週次" }) {
                guard hasDay else { return nil }
                hasDay = false
                sections += 1
            } else if row.contains(where: isDaySection) {
                guard !hasDay else { return nil }
                hasDay = true
            } else if row.contains(where: { HorizontalGridParser.parseTimeRange($0.text) != nil }) {
                guard sections > 0, !hasDay, row.count >= 5 else { return nil }
                count += 1
            } else if sections > 0, row.count >= 3 {
                // A partial row may have lost its time field entirely.
                return nil
            }
        }
        guard !hasDay, sections >= 2, count >= 3 else { return nil }
        let records = ListScheduleParser.parse(items, slots: SharedSettings.periodSlots)
        guard records.count == count, records.allSatisfy({
            $0.canCommit && !$0.weeks.isEmpty && !$0.teacher.isEmpty && !$0.classroom.isEmpty
        }) else { return nil }
        return ExtractedDocument(items: items, schoolRows: records)
    }

    private static func focused(_ image: CGImage, seed: [TextItem]) async throws -> [TextItem] {
        try Task.checkCancellation()
        let chinese = seed.contains { $0.text.contains("週") || $0.text.contains("節") } ? "zh-Hant" : "zh-Hans"
        return try await TextExtractor.read(image, page: 0, codesOnly: false,
                                            preference: [chinese, "en-US"], auto: false, tableMode: true)
    }

    private static func periodGrid(_ image: CGImage, grid: SchoolRules, seed: [TextItem]) async throws -> ExtractedDocument? {
        let height = grid.h, width = grid.w
        let ys = grid.across.filter { grid.separator($0, 0.08, 0.9, tolerance: 0.002) }
        guard ys.count >= 4, ys.count <= 26, let top = ys.first, let bottom = ys.last, bottom - top > 0.30 else { return nil }
        let xs = grid.down.filter { grid.hasColumnLine($0, from: top, to: bottom) }
        guard xs.count >= 4, xs.count <= 10 else { return nil }
        var edges = xs.map { Int(($0 * CGFloat(width)).rounded()) }
        let pitch = zip(edges, edges.dropFirst()).map { $1 - $0 }.sorted()[edges.count / 2 - 1]
        guard pitch >= 32 else { return nil }
        if edges[0] > pitch / 2 { edges.insert(0, at: 0) }
        if width - edges.last! > pitch / 2 { edges.append(width) }
        let rows = ys.map { Int(($0 * CGFloat(height)).rounded()) }
        let gap = Int(Double(pitch) * 0.32)
        let outWidth = width + edges.count * gap * 2
        guard outWidth * height <= 32_000_000,
              let page = CGContext(data: nil, width: outWidth, height: height, bitsPerComponent: 8,
                     bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        page.setFillColor(gray: 1, alpha: 1)
        page.fill(CGRect(x: 0, y: 0, width: outWidth, height: height))
        // Vision can span several adjacent cells with a single observation.
        // Read their original pixels with gutters, in one pass instead of one request per cell.
        let inset = max(1, min(5, pitch / 45))
        for col in 0..<(edges.count - 1) {
            for row in 0..<(rows.count - 1) {
                let x = edges[col] + inset, y = rows[row] + inset
                let w = edges[col + 1] - x - 1, h = rows[row + 1] - y - 1
                guard w > 8, h > 8,
                      let crop = image.cropping(to: CGRect(x: x, y: y, width: w, height: h)) else { continue }
                page.draw(crop, in: CGRect(x: x + gap * (2 * col + 1), y: height - y - h, width: w, height: h))
            }
        }
        guard let separated = page.makeImage() else { return nil }
        let observed = try await focused(separated, seed: seed)
        var cells = [[[TextItem]]](repeating: [[TextItem]](repeating: [], count: edges.count - 1),
                                    count: rows.count - 1)
        for var item in observed {
            let x = item.rect.midX * CGFloat(outWidth)
            guard let row = (0..<(ys.count - 1)).first(where: { ys[$0] <= item.rect.midY && item.rect.midY < ys[$0+1] }),
                  let col = (0..<(edges.count - 1)).first(where: {
                      let center = x - CGFloat(gap * (2 * $0 + 1))
                      return center >= CGFloat(edges[$0]) && center <= CGFloat(edges[$0+1])
                  }) else { continue }
            item.rect.origin.x = (item.rect.minX * CGFloat(outWidth) - CGFloat(gap * (2 * col + 1))) / CGFloat(width)
            item.rect.size.width *= CGFloat(outWidth) / CGFloat(width)
            cells[row][col].append(item)
        }
        let header = cells[0].map { cell in
            cell.compactMap { HorizontalGridParser.explicitDayLabel($0.text) }.first
        }
        let labeled = header.compactMap { $0 }
        guard labeled.count >= 3, Set(labeled).count == labeled.count, header[0] == nil else { return nil }
        let heading = seed.filter { $0.rect.midY < top && ($0.text.contains("周") || $0.text.contains("週")) }
        let term = heading.compactMap { WeeksParser.printedRange(in: $0.text) }.first
        var output: [CourseDraft] = []
        var skipped = false
        for row in cells.dropFirst() {
            try Task.checkCancellation()
            let labels = row[0].map { WeeksParser.normalized($0.text).replacingOccurrences(of: "節", with: "节") }
            let original = seed.filter { item in
                item.rect.midX * CGFloat(width) < CGFloat(edges[1]) &&
                row[0].contains { abs($0.rect.midY - item.rect.midY) < 0.012 }
            }.map(\.text)
            let evidence = labels + original
            guard let period = evidence.compactMap(HorizontalGridParser.parsePeriodRange).first,
                  let time = evidence.compactMap(HorizontalGridParser.parseTimeRange).first else {
                if row.dropFirst().contains(where: { !$0.isEmpty }) { skipped = true }
                continue
            }
            for col in 1..<row.count where !row[col].isEmpty {
                guard let day = header[col] else { skipped = true; continue }
                let lines = row[col].sorted { $0.rect.midY < $1.rect.midY }
                let left = CGFloat(edges[col]) / CGFloat(width), right = CGFloat(edges[col+1]) / CGFloat(width)
                let original = seed.filter {
                    $0.rect.midX > left && $0.rect.midX < right && $0.rect.width < (right - left) * 1.1
                }
                guard let course = courseCell(lines, day: day, period: period, time: time, term: term, original: original) else {
                    skipped = true
                    continue
                }
                output.append(course)
            }
        }
        guard output.count >= 3, output.contains(where: { !$0.weeks.isEmpty }) else { return nil }
        restoreRepeatedTitles(&output, seed: seed)
        return ExtractedDocument(items: seed, schoolRows: output, schoolUnplaced: skipped)
    }

    private static func courseCell(_ lines: [TextItem], day: Int, period: (Int, Int),
                                   time: (Int, Int), term: ClosedRange<Int>?, original: [TextItem]) -> CourseDraft? {
        var body: [String] = []
        var weekText = ""
        for item in lines {
            let clean = item.text.trimmingCharacters(in: CharacterSet(charactersIn: " \n\t|｜—_"))
            guard !clean.isEmpty, clean != "-", clean != "一" else { continue }
            let t = WeeksParser.normalized(clean).filter { !$0.isWhitespace }
            let numericWeeks = t.range(of: #"^\(?第?\d{1,2}(?:[-,、]\d{1,2})+[周局居問]?(?:\(?[单双每]周?\)?)?\)?$"#,
                                       options: .regularExpression) != nil
            if numericWeeks || t.range(of: #"^[(第]*(?:\d{1,2}周|[每单双]周?)\)?$"#, options: .regularExpression) != nil {
                weekText += t
            } else {
                let match = original.first { abs($0.rect.midY - item.rect.midY) < item.rect.height * 0.4 }
                if let match, match.confidence > item.confidence, match.text.count == clean.count,
                   !match.text.contains("|"), match.text.first == clean.first {
                    body.append(match.text)
                } else {
                    body.append(clean)
                }
            }
        }
        guard !body.isEmpty else { return nil }
        var room = "", teacher = ""
        if let last = body.last, body.count > 1,
           last.range(of: #"\d|[楼樓馆館场場室苑廳厅區区]$"#, options: .regularExpression) != nil {
            room = body.removeLast()
        }
        if let last = body.last, body.count > 1, !OCRCleanup.courseContinuations.contains(last),
           last.range(of: #"^[\p{Han}·]{2,6}$|^.{1,20}(?:老师|教師|教授)$"#, options: .regularExpression) != nil {
            teacher = body.removeLast()
        }
        let title = OCRTextJoiner.join(body)
        guard !title.isEmpty else { return nil }
        let range = WeeksParser.printedRange(in: weekText)
        if !weekText.contains(where: \.isNumber), !weekText.contains("每"), let term {
            weekText = "\(term.lowerBound)-\(term.upperBound)" + weekText
        }
        var result = CourseDraft(name: title, classroom: room, teacher: teacher, weekday: day,
                                 startPeriod: period.0, endPeriod: period.1, startMinutes: time.0, endMinutes: time.1,
                                 weeks: WeeksParser.parse(weekText), weekRange: range ?? WeeksParser.printedRange(in: weekText))
        result.complete(with: SharedSettings.periodSlots)
        return result.isValid ? result : nil
    }

    // A second reading may substitute one character in a long title. Only use
    // a spelling that is also visible on the original page in the same role.
    private static func restoreRepeatedTitles(_ rows: inout [CourseDraft], seed: [TextItem]) {
        let page = seed.map { $0.text.filter { !$0.isWhitespace } }.joined(separator: "\n")
        let initial = rows
        let standalone = Set(seed.map { $0.text.filter { !$0.isWhitespace } })
        for i in rows.indices {
            let row = rows[i]
            guard !row.teacher.isEmpty, !row.classroom.isEmpty,
                  row.name.count >= 6 else { continue }
            // A capital I is commonly read as a digit in a crowded column.
            // Require an isolated observation of the Roman suffix and a
            // matching instructor, room and title elsewhere on this page.
            if row.name.hasSuffix("(1)") || row.name.hasSuffix("(l)") {
                let roman = String(row.name.dropLast(3)) + "(I)"
                if !standalone.contains(row.name), standalone.contains(roman),
                   initial.contains(where: {
                       $0.name == roman && $0.teacher == row.teacher && $0.ocrRoomKey == row.ocrRoomKey
                   }) {
                    rows[i].name = roman
                    continue
                }
            }
            guard !page.contains(row.name) else { continue }
            let candidates = initial.filter {
                $0.classroom.filter { !$0.isWhitespace } == row.classroom.filter { !$0.isWhitespace } &&
                $0.teacher == row.teacher && $0.name.count == row.name.count && page.contains($0.name) &&
                zip($0.name, row.name).filter({ $0 != $1 }).count == 1
            }
            if Set(candidates.map(\.name)).count == 1, let match = candidates.first {
                rows[i].name = match.name
            }
        }
    }
}

extension PrintedTimetable {
    private static func tick(_ item: TextItem) -> Int? {
        guard item.text.contains(":") || item.text.contains("：") else { return nil }
        return TimeFormat.minutes(from: item.text)
    }

    /// The left caption (which may start on Sunday) identifies a band.
    /// Repeated ticks calibrate the horizontal time scale, not the weekdays.
    static func timeBands(_ items: [TextItem], grid: SchoolRules) -> ExtractedDocument? {
        let axes = LayoutRows.group(items.filter { tick($0) != nil }).filter { $0.count >= 3 }
        guard (3...7).contains(axes.count) else { return nil }
        var samples: [Int: [CGFloat]] = [:]
        for axis in axes {
            for item in axis {
                if let minute = tick(item) { samples[minute, default: []].append(item.rect.midX) }
            }
        }
        let times = samples.filter { $0.value.count >= max(2, axes.count / 2) }.keys.sorted()
        guard times.count >= 3, let first = times.first, let last = times.last else { return nil }
        func position(_ time: Int) -> CGFloat {
            let values = samples[time]!.sorted()
            return values[values.count / 2]
        }
        let startX = position(first)
        let span = position(last) - startX
        guard span > 0.35 else { return nil }
        let scale = CGFloat(last - first) / span
        for time in times where abs(CGFloat(time - first) - (position(time) - startX) * scale) > 12 { return nil }
        func timeAt(_ x: CGFloat) -> Int {
            let t = CGFloat(first) + (x - startX) * scale
            return min(last, max(first, Int((t / 5).rounded()) * 5))
        }
        let ticks = axes.map { $0[$0.count / 2].rect.midY }
        var drafts: [CourseDraft] = []
        var days = Set<Int>()
        var incomplete = false
        for (index, y) in ticks.enumerated() {
            let bottom = index + 1 < ticks.count ? ticks[index + 1] : 1
            let band = items.filter { $0.rect.midY > y && $0.rect.midY < bottom && tick($0) == nil }
            let labels = band.filter { $0.rect.midX < startX }.compactMap {
                HorizontalGridParser.explicitDayLabel($0.text.trimmingCharacters(in: CharacterSet(charactersIn: "()（） ")))
            }
            guard let day = labels.first, Set(labels).count == 1, days.insert(day).inserted else { return nil }
            let anchors = band.filter { item in
                guard item.rect.midX > startX else { return false }
                let label = WeeksParser.normalized(item.text).filter { !$0.isWhitespace }
                return label.range(of: #"^\(?(?:每|单|双|第?[0-9,、-]+)周(?:\([单双]周?\))?\)?$"#,
                                   options: .regularExpression) != nil
            }
            if anchors.isEmpty { incomplete = true }
            for label in anchors {
                guard let edges = cardEdges(at: label.rect, grid: grid) else { incomplete = true; continue }
                let above = band.filter {
                    $0.rect.midX > edges.lowerBound && $0.rect.midX < edges.upperBound &&
                    $0.rect.midY < label.rect.midY - label.rect.height * 0.45 &&
                    $0.rect.midY > y + (label.rect.midY - y) * 0.32
                }
                let lines = LayoutRows.group(above).map { $0.map(\.text).joined(separator: " ") }
                guard lines.count >= 2, let detail = lines.last else { incomplete = true; continue }
                let title = OCRTextJoiner.join(Array(lines.dropLast()))
                let fields = detail.components(separatedBy: CharacterSet(charactersIn: "|｜"))
                var teacher = "", room = ""
                if fields.count == 2 {
                    teacher = fields[0]
                    room = fields[1]
                } else if let end = detail.range(of: #"老师|老師|教师组|教師組|教授|组|組"#, options: .regularExpression) {
                    teacher = String(detail[..<end.upperBound])
                    room = String(detail[end.upperBound...])
                }
                let weeks = WeeksParser.parse(label.text)
                guard !weeks.isEmpty || WeeksParser.normalized(label.text).contains("每") else { incomplete = true; continue }
                var draft = CourseDraft(name: title, classroom: room, teacher: teacher, weekday: day,
                                        startMinutes: timeAt(edges.lowerBound), endMinutes: timeAt(edges.upperBound),
                                        weeks: weeks, weekRange: WeeksParser.printedRange(in: label.text), estimatedTime: true)
                draft.complete(with: [])
                guard draft.canCommit else { incomplete = true; continue }
                drafts.append(draft)
            }
        }
        guard drafts.count >= 3, drafts.count >= days.count else { return nil }
        return ExtractedDocument(items: items, schoolRows: drafts, schoolUnplaced: incomplete)
    }

    /// Find the two continuous strokes around this week label. Short text
    /// strokes and the tick marks above the card do not span the sample.
    private static func cardEdges(at rect: CGRect, grid: SchoolRules) -> ClosedRange<CGFloat>? {
        let w = grid.w, h = grid.h
        let top = max(0, Int((rect.midY - rect.height * 2.4) * CGFloat(h)))
        let bottom = min(h, Int(rect.midY * CGFloat(h)))
        guard bottom - top > 10 else { return nil }
        func isBorder(_ x: Int) -> Bool {
            var dark = 0
            for y in top..<bottom where grid.gray[y * w + x] < 198 { dark += 1 }
            return dark * 5 >= 4 * (bottom - top)
        }
        let center = Int(rect.midX * CGFloat(w))
        guard (1..<w).contains(center),
              let left = stride(from: center, through: 0, by: -1).first(where: isBorder),
              let right = (center..<w).first(where: isBorder),
              right - left >= w / 15 else { return nil }
        return (CGFloat(left) / CGFloat(w))...(CGFloat(right) / CGFloat(w))
    }
}
