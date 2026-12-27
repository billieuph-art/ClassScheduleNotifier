import Foundation

enum ParseEngine {
    case appleIntelligence, rules, calendar, mixed

    var label: String {
        switch self {
        case .appleIntelligence: L.t("Apple 智能识别")
        case .rules: L.t("本地规则识别")
        case .calendar: L.t("日历文件导入")
        case .mixed: L.t("智能 + 规则联合识别")
        }
    }

    var symbol: String {
        switch self {
        case .appleIntelligence: "apple.intelligence"
        case .rules: "text.viewfinder"
        case .calendar: "calendar"
        case .mixed: "sparkles"
        }
    }
}

struct ImportOutcome {
    var drafts: [CourseDraft]
    var engine: ParseEngine
    /// 截图顶栏识别到的教学周，如「第13周」→ 13；没有则为 nil。
    var detectedTeachingWeek: Int? = nil
    var hasUnlabeledGridCells: Bool = false
    var requiresWeekChoice: Bool = false
    var printedCardCount: Int = 0

    // Drafts already carry the week applied by the importer. Do not treat
    // that derived [week] as an independent per-course recurrence rule.
    var initialWeekScope: ImportWeekScope {
        if requiresWeekChoice { return .screenshotWeek }
        if let week = detectedTeachingWeek, drafts.allSatisfy({ $0.weeks == [week] }) {
            return .screenshotWeek
        }
        return ImportWeekScope.defaultScope(detectedWeek: detectedTeachingWeek,
                                            hasPerCourseWeeks: drafts.contains { !$0.weeks.isEmpty })
    }

    var previewDrafts: [CourseDraft] {
        drafts.map { value in
            var draft = value
            draft.applyImportSafety()
            return draft
        }.sorted { ($0.weekday, $0.startMinutes, $0.startPeriod) < ($1.weekday, $1.startMinutes, $1.startPeriod) }
    }
}

enum ScheduleImporter {
    static func parse(_ original: ExtractedDocument) async -> ImportOutcome {
        if let rows = original.schoolRows {
            return ImportOutcome(drafts: rows, engine: .rules, hasUnlabeledGridCells: original.schoolUnplaced)
        }
        let document = International.document(original)
        if document.items.isEmpty, document.icsCourses.isEmpty,
           let rows = International.records(document.plainText, slots: SharedSettings.periodSlots) {
            // An explicit table can list parallel classes taught by different people.
            var seen = Set<String>()
            let distinct = rows.filter {
                seen.insert($0.dedupeKey + "|" + $0.teacher + "|" + ($0.invalidWeekInput ?? "")).inserted
            }
            return ImportOutcome(drafts: distinct, engine: .rules)
        }
        let slots = SharedSettings.periodSlots
        if !document.icsCourses.isEmpty {
            return ImportOutcome(drafts: document.icsCourses, engine: .calendar, detectedTeachingWeek: nil)
        }

        if !document.items.isEmpty && document.plainText.isEmpty {
            // A cropped image may show course cards but omit all weekday
            // evidence. Neither the rules nor AI should silently pick a day.
            let labels = document.items.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            let visibleDays = labels.filter { label in
                !label.contains("今天") && !label.contains("明天") &&
                WeekdayName.detect(in: label.replacingOccurrences(of: "週", with: "周")
                    .replacingOccurrences(of: "禮拜", with: "礼拜"), allowBare: false) != nil
            }
            let dateLabels = labels.filter {
                $0.range(of: #"^(?:\d{1,2}[/.-]\d{1,2}|(?:今天|明天)\s*\d{1,2}[/.-]\d{1,2})$"#,
                         options: .regularExpression) != nil
            }
            let bareDays = Set(labels.filter { $0.count == 1 && WeekdayName.detect(in: $0, allowBare: true) != nil })
            guard !visibleDays.isEmpty || !dateLabels.isEmpty || bareDays.count >= 2 else {
                return ImportOutcome(drafts: [], engine: .rules)
            }
        }

        let layout = TextExtractor.layoutDescription(document.items)
        let rowsText = Set(document.items.map(\.page)).sorted()
            .flatMap { page in LayoutRows.group(document.items.filter { $0.page == page }) }
            .map { row in
                if row.count >= 3 { return row.map(\.text).joined(separator: " ") }
                return OCRTextJoiner.join(row.map(\.text))
            }
            .joined(separator: "\n")
        let plain = [document.plainText, rowsText].filter { !$0.isEmpty }.joined(separator: "\n")
        let aiInput = [layout, document.items.isEmpty ? document.plainText : ""].filter { !$0.isEmpty }.joined(separator: "\n")

        let detectedWeek = document.snapshotWeek ?? TeachingWeekDetector.currentWeek(in: plain)
        // A fallback parser must retain the same missing-cell and week checks.
        let cardCount = document.printedCards.count
        let weeklyGrid = cardCount > 0 ||
            (document.items.contains { $0.text.contains("@") || $0.text.contains("＠") } &&
             document.items.contains { $0.text.contains("今天") || $0.text.contains("本周") })
        func outcome(_ drafts: [CourseDraft], engine: ParseEngine, skipped: Bool = false) -> ImportOutcome {
            ImportOutcome(drafts: drafts, engine: engine, detectedTeachingWeek: detectedWeek,
                          hasUnlabeledGridCells: skipped || cardCount > drafts.count,
                          requiresWeekChoice: weeklyGrid && detectedWeek == nil && drafts.allSatisfy { $0.weeks.isEmpty },
                          printedCardCount: cardCount)
        }
        // A stored screenshot may be from another teaching week. Reading it
        // must not move the user's semester, even before they tap Save.
        if let cards = GridHeuristicParser.parsePrintedCards(document.printedCards, items: document.items, slots: slots) {
            var checked = dedupe(cards.drafts.filter(isAcceptableDraft))
            if detectedWeek != nil {
                applyWeekScope(.screenshotWeek, detectedWeek: detectedWeek, to: &checked)
            }
            return outcome(checked, engine: .rules,
                           skipped: cards.hasUnlabeledCells || checked.count < cards.drafts.count)
        }

        if let grid = HorizontalGridParser.parseExplicitGrid(document.items, slots: slots) {
            var checked = dedupe(grid.drafts.filter(isAcceptableDraft))
            if checked.count >= 2, checked.count == grid.drafts.count {
                checked = standardizeIsolatedTeacherVariants(checked, items: document.items)
                let scope = ImportWeekScope.defaultScope(detectedWeek: detectedWeek, hasPerCourseWeeks: checked.contains { !$0.weeks.isEmpty })
                applyWeekScope(scope, detectedWeek: detectedWeek, to: &checked)
                return outcome(checked, engine: .rules, skipped: grid.hasUnlabeledCells)
            }
        }
        let ruleDrafts = ruleBasedDrafts(items: document.items, plain: plain, slots: slots)
        let ruleScore = quality(ruleDrafts)
        // 课程数和教室字段完整，不代表整张课表已识别完整。
        // 至少覆盖 3 个不同星期且识别到 4 条课程，才允许跳过 AI 复核；
        // 否则像超星课表只识别出周一、周三两条时，会被错误地当成完整网格。
        let ruleWeekdayCoverage = Set(ruleDrafts.map(\.weekday)).count
        let strongGrid = ruleDrafts.count >= 4 && ruleWeekdayCoverage >= 3
            && ruleScore >= 12
            && ruleDrafts.filter { !$0.classroom.isEmpty }.count >= max(2, (ruleDrafts.count + 1) / 2)

        var aiDrafts: [CourseDraft] = []
        if !strongGrid, SharedSettings.useAppleIntelligence && AIScheduleExtractor.isAvailable && !aiInput.isEmpty {
            do {
                aiDrafts = try await AIScheduleExtractor.extract(from: aiInput, slots: slots)
            } catch {
                print("Apple 智能识别失败，改用本地规则：\(error)")
            }
        }
        let aiScore = quality(aiDrafts)

        let drafts: [CourseDraft]
        let engine: ParseEngine
        if strongGrid || (ruleScore >= 8 && ruleScore >= aiScore) {
            if !aiDrafts.isEmpty, !strongGrid {
                drafts = fuseCandidates(primary: ruleDrafts, secondary: aiDrafts, fillWeeks: false)
                engine = .mixed
            } else {
                drafts = dedupe(ruleDrafts)
                engine = .rules
            }
        } else if aiScore >= 8 && !aiDrafts.isEmpty {
            if !ruleDrafts.isEmpty {
                drafts = fuseCandidates(primary: aiDrafts, secondary: ruleDrafts)
                engine = .mixed
            } else {
                drafts = dedupe(aiDrafts)
                engine = .appleIntelligence
            }
        } else if !ruleDrafts.isEmpty {
            drafts = dedupe(ruleDrafts)
            engine = .rules
        } else {
            drafts = dedupe(aiDrafts)
            engine = .appleIntelligence
        }

        var scoped = drafts.filter(isAcceptableDraft)
        let scope = ImportWeekScope.defaultScope(detectedWeek: detectedWeek,
                                                 hasPerCourseWeeks: scoped.contains { !$0.weeks.isEmpty })
        applyWeekScope(scope, detectedWeek: detectedWeek, to: &scoped)
        return outcome(scoped, engine: engine)
    }

    /// 把周次范围写回草稿。
    static func applyWeekScope(_ scope: ImportWeekScope, detectedWeek: Int?, to drafts: inout [CourseDraft],
                               overwriteExplicit: Bool = false) {
        if scope == .autoDetected || (scope == .screenshotWeek && detectedWeek == nil) { return }
        let weeks = scope.weeks(detectedWeek: detectedWeek)
        for index in drafts.indices {
            if !overwriteExplicit, !drafts[index].weeks.isEmpty { continue }
            drafts[index].invalidWeekInput = nil
            if scope == .oddWeeks || scope == .evenWeeks {
                let bounds = drafts[index].weekRange ?? ImportWeekScope.defaultRange
                let values = WeeksParser.alternating(odd: scope == .oddWeeks, in: bounds)
                if !values.isEmpty {
                    drafts[index].weekRange = bounds
                    drafts[index].weeks = values
                }
            } else {
                drafts[index].weeks = weeks
            }
        }
    }

    private static func ruleBasedDrafts(items: [TextItem], plain: String, slots: [PeriodSlot]) -> [CourseDraft] {
        if let cards = HorizontalGridParser.parseDayCards(items, slots: slots) {
            let clean = dedupe(cards.filter(isAcceptableDraft))
            if clean.count == cards.count { return clean }
        }
        // 四种版式并行：星期列网格、星期行网格、列表、时间轴；分别解析后按质量选优。
        let horizontal = HorizontalGridParser.parse(items, slots: slots)
        let list = ListScheduleParser.parse(items, slots: slots)
        let grid = GridHeuristicParser.parse(items, slots: slots)
        let timeline = TimelineScheduleParser.parse(items, slots: slots)
        let lines = LineHeuristicParser.parse(plain, slots: slots)

        let candidates = [
            ("horizontal", horizontal),
            ("list", list),
            ("grid", grid),
            ("timeline", timeline),
            ("lines", lines),
        ]
        let ranked = candidates
            .map { pair -> (String, [CourseDraft], Int) in
                let clean = dedupe(pair.1.filter(isAcceptableDraft))
                var score = quality(clean)
                let atRoomCount = clean.filter {
                    !$0.classroom.isEmpty
                        && $0.classroom.range(of: #"\d{3,}"#, options: .regularExpression) != nil
                        && $0.name.count >= 4
                }.count

                if pair.0 == "lines" {
                    let withPeriod = clean.filter { $0.startPeriod > 0 || $0.hasClockTime }.count
                    score = withPeriod * 3
                    if withPeriod < 3 { score = min(score, 2) }
                }
                if pair.0 == "horizontal", clean.count >= 2 {
                    score += 14
                    score += clean.filter { $0.startPeriod > 0 || $0.endMinutes > $0.startMinutes }.count * 2
                    score += clean.filter { !$0.classroom.isEmpty }.count * 2
                }
                if pair.0 == "grid" {
                    let weekdayCoverage = Set(clean.map(\.weekday)).count
                    if clean.count >= 2 {
                        score += clean.filter { !$0.classroom.isEmpty }.count * 3
                        score += clean.filter { $0.startPeriod > 0 }.count * 2
                        score += 12
                    }
                    // 两条带 @ 教室的记录不代表整张课表完整；只有覆盖多个星期且
                    // 课程数量达到最低门槛时，才给网格解析完整性加权。
                    if atRoomCount >= 4 && weekdayCoverage >= 3 { score += 40 }
                    else if atRoomCount >= 2 { score += 6 }
                }
                if pair.0 == "list", clean.count >= 3 {
                    score += clean.filter { $0.startPeriod > 0 || $0.endMinutes > $0.startMinutes }.count * 2
                    score += 10
                    if atRoomCount > 0 { score -= 20 }
                }
                if pair.0 == "timeline", clean.count >= 3 { score += 10 }
                return (pair.0, clean, score)
            }
            .sorted { $0.2 > $1.2 }

        guard let best = ranked.first, best.2 > 0, !best.1.isEmpty else {
            return dedupe((horizontal + list + grid + timeline).filter(isAcceptableDraft))
        }

        var drafts = best.1
        let primaryWeekdays = Set(best.1.map(\.weekday)).count
        let primaryLooksComplete = best.1.count >= 4 && primaryWeekdays >= 3
        let bestIsSpatialGrid = best.0 == "horizontal" || best.0 == "grid"

        if !primaryLooksComplete {
            // 稀疏网格结果不能独占导入结果。超星截图中，某个解析器可能只识别
            // 出周一/周三，而列表/时间轴/另一套网格解析仍能找到周二/周五。
            // 将有效候选做按星期+节次的融合，保留主候选字段，并补入未匹配课程。
            for candidate in ranked.dropFirst() where candidate.2 > 0 && !candidate.1.isEmpty {
                drafts = fuseCandidates(primary: drafts, secondary: candidate.1)
            }
        } else if !bestIsSpatialGrid,
                  let second = ranked.dropFirst().first,
                  second.0 != "lines", best.0 != "lines",
                  second.2 >= best.2 / 2, !second.1.isEmpty {
            drafts = fuseCandidates(primary: drafts, secondary: second.1)
        }
        return drafts.filter(isAcceptableDraft)
    }

    /// Vision occasionally mixes one traditional glyph into a repeated name
    /// in a clearly simplified table. Only standardize a one-off variant if
    /// the exact simplified spelling is independently present in >=3 cells.
    /// A unique name, or one written consistently in traditional script, is
    /// left alone rather than inferred from another teacher.
    private static func standardizeIsolatedTeacherVariants(_ drafts: [CourseDraft], items: [TextItem]) -> [CourseDraft] {
        let simplifiedLabels = items.filter { $0.text.contains("教师:") || $0.text.contains("教师：") }.count
        let traditionalLabels = items.filter { $0.text.contains("教師:") || $0.text.contains("教師：") }.count
        guard simplifiedLabels >= 10, simplifiedLabels >= 4 * traditionalLabels else { return drafts }
        let teacherCounts = Dictionary(grouping: drafts.filter { !$0.teacher.isEmpty }, by: \.teacher)
            .mapValues(\.count)
        let transform = StringTransform("Traditional-Simplified")
        return drafts.map { value in
            let original = value.teacher
            guard teacherCounts[original] == 1,
                  let standardized = original.applyingTransform(transform, reverse: false), standardized != original,
                  original.count == standardized.count,
                  zip(original, standardized).filter({ $0.0 != $0.1 }).count == 1,
                  (teacherCounts[standardized] ?? 0) >= 3 else { return value }
            var corrected = value
            corrected.teacher = standardized
            return corrected
        }
    }

    private static func isAcceptableDraft(_ draft: CourseDraft) -> Bool {
        guard !draft.name.isEmpty, draft.isValid else { return false }
        guard !ScheduleJunk.isNonCourseText(draft.name) else { return false }
        guard !OCRCleanup.isBogusCourseName(draft.name) else { return false }
        guard !OCRCleanup.looksLikePersonNameOnly(draft.name) else { return false }
        return true
    }

    /// 分数越高表示课名越完整、教室越像真的、节次与时间一致。
    private static func quality(_ drafts: [CourseDraft]) -> Int {
        drafts.reduce(0) { score, draft in
            var s = 0
            if ScheduleJunk.isNonCourseText(draft.name) || OCRCleanup.isBogusCourseName(draft.name) { return score - 40 }
            if OCRCleanup.looksLikePersonNameOnly(draft.name) { return score - 40 }
            if draft.name.count >= 4 { s += 3 }
            if draft.name.count >= 6 { s += 3 }
            if draft.name.count >= 8 { s += 2 }
            if !draft.classroom.isEmpty { s += 4 }
            if draft.classroom.range(of: #"\d{2,5}|[A-Za-z]\-?\d{2,4}"#, options: .regularExpression) != nil { s += 4 }
            if !draft.teacher.isEmpty, draft.teacher != draft.name { s += 4 }
            if !draft.weeks.isEmpty { s += 2 }
            if draft.name.contains("@") { s -= 8 }
            if draft.name.count <= 3 { s -= 8 }
            if draft.startPeriod <= 0 && !draft.hasClockTime { s -= 6 }
            if draft.name.count <= 4 && draft.classroom.isEmpty { s -= 6 }
            if draft.name.contains("楼") || draft.name.contains("馆") { s -= 6 }
            if draft.startPeriod >= 1, draft.endPeriod >= draft.startPeriod { s += 4 }
            if draft.endMinutes > draft.startMinutes { s += 2 }
            if let mapped = PeriodTable.periods(startMinutes: draft.startMinutes, endMinutes: draft.endMinutes, in: SharedSettings.periodSlots),
               mapped.0 == draft.startPeriod, mapped.1 == draft.endPeriod { s += 3 }
            return score + max(0, s)
        }
    }

    /// 所有 OCR 候选使用同一套匹配标准。教室相同或课程前缀相同都不能作为身份依据。
    static func fuseCandidates(primary: [CourseDraft], secondary: [CourseDraft],
                               fillWeeks: Bool = true) -> [CourseDraft] {
        var result = primary
        for draft in secondary {
            let matches = result.indices.filter { sameOccurrence(result[$0], draft) }
            guard let index = matches.first else {
                result.append(draft)
                continue
            }
            // 一条无周次/教室的候选可能同时匹配多条不同的明确记录。不要猜测关联，
            // 也不要额外添加一条可能被确认页当成「每周」的重复课程。
            guard matches.count == 1 else { continue }
            if result[index].classroom.isEmpty { result[index].classroom = draft.classroom }
            if result[index].teacher.isEmpty { result[index].teacher = draft.teacher }
            if fillWeeks, result[index].weeks.isEmpty, !draft.weeks.isEmpty {
                result[index].weeks = draft.weeks
                result[index].weekRange = draft.weekRange
            }
            if result[index].startPeriod <= 0, draft.startPeriod > 0,
               !result[index].hasClockTime ||
                (result[index].startMinutes == draft.startMinutes && result[index].endMinutes == draft.endMinutes) {
                result[index].startPeriod = draft.startPeriod
                result[index].endPeriod = draft.endPeriod
            }
            if result[index].endMinutes <= result[index].startMinutes,
               draft.endMinutes > draft.startMinutes {
                result[index].startMinutes = draft.startMinutes
                result[index].endMinutes = draft.endMinutes
            }
        }
        return dedupe(result).sorted {
            ($0.weekday, $0.startPeriod, $0.startMinutes, $0.name)
                < ($1.weekday, $1.startPeriod, $1.startMinutes, $1.name)
        }
    }

    private static func sameOccurrence(_ a: CourseDraft, _ b: CourseDraft) -> Bool {
        guard a.weekday == b.weekday,
              !a.ocrNameKey.isEmpty, a.ocrNameKey == b.ocrNameKey else { return false }
        if !a.ocrRoomKey.isEmpty, !b.ocrRoomKey.isEmpty, a.ocrRoomKey != b.ocrRoomKey { return false }
        if !a.weeks.isEmpty, !b.weeks.isEmpty, Set(a.weeks) != Set(b.weeks) { return false }
        if a.startPeriod > 0, a.endPeriod >= a.startPeriod,
           b.startPeriod > 0, b.endPeriod >= b.startPeriod {
            guard a.startPeriod == b.startPeriod && a.endPeriod == b.endPeriod else { return false }
            return !a.hasClockTime || !b.hasClockTime ||
                (a.startMinutes == b.startMinutes && a.endMinutes == b.endMinutes)
        }
        if a.startPeriod <= 0, b.startPeriod <= 0 {
            return a.hasClockTime && b.hasClockTime &&
                a.startMinutes == b.startMinutes && a.endMinutes == b.endMinutes
        }
        // Without two period labels, clock ranges must match exactly.
        // Nearby clock ranges can be deliberate schedule differences.
        return a.hasClockTime && b.hasClockTime &&
            a.startMinutes == b.startMinutes && a.endMinutes == b.endMinutes
    }

    private static func dedupe(_ drafts: [CourseDraft]) -> [CourseDraft] {
        var seen = Set<String>()
        return drafts.filter { seen.insert($0.dedupeKey).inserted }
    }
}
