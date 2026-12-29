import Foundation
import CoreGraphics

@main
enum LiveOCRCandidateTests {
    static func main() async {
        func draft(_ name: String, day: Int = 1, start: Int = 1, end: Int = 2,
                   room: String = "", teacher: String = "", weeks: [Int] = [],
                   from: Int = 0, to: Int = 0) -> CourseDraft {
            CourseDraft(name: name, classroom: room, teacher: teacher, weekday: day,
                        startPeriod: start, endPeriod: end, startMinutes: from,
                        endMinutes: to, weeks: weeks)
        }
        var failures = 0
        func check(_ condition: Bool, _ message: String) {
            print(condition ? "PASS \(message)" : "FAIL \(message)")
            if !condition { failures += 1 }
        }
        // Existing lookup keys use a literal backslash. Only the displayed
        // message should contain a real line break before the error detail.
        for code in ["zh-Hans", "zh-Hant"] {
            let directory = URL(fileURLWithPath: "Shared/Core/\(code).lproj", isDirectory: true)
            let table = Bundle(url: directory)
            for key in ["课程未能保存，请重试。\\n{0}", "请求失败：{0}\\n请在系统设置中查看 Classio 的通知权限。"] {
                let text = table?.localizedString(forKey: key, value: "", table: nil) ?? ""
                check(!text.contains("\\n") && text.components(separatedBy: "\n").count == 2
                    && text.components(separatedBy: "{0}").count == 2, "\(code) error message line break and detail")
            }
        }
        let majorNames = ["我的专业","我的專業","My major","専攻","내 전공","Ma filière","Mi carrera","Bölümüm"]
        let subjects = ["物理","物理","Physics","物理学","물리학","Physique","Física","Fizik"]
        for (i, language) in L.languages.enumerated() {
            check(StudyLabels.major("我的专业", language: language) == majorNames[i]
                  && StudyLabels.major("未分类专业", language: language) != "我的专业"
                  && StudyLabels.major("Design B-2", language: language) == "Design B-2",
                  "\(language) default folder labels preserve custom majors")
            check(subjects.allSatisfy { StudyLabels.title($0, language: language) == subjects[i] },
                  "\(language) subject label from every supported interface")
            let distinct = ["一","二","-","="].compactMap { StudyLabels.title("物理" + $0, language: language) }
            check(Set(distinct).count == 4 && distinct.allSatisfy { $0.hasPrefix(subjects[i]) },
                  "\(language) preserve course levels and ambiguous punctuation")
        }
        check(StudyLabels.title("编译原理 A7", language: "zh-Hant") == "編譯原理 A7"
              && StudyLabels.title("編譯原理 A7", language: "zh-Hans") == "编译原理 A7",
              "convert Chinese scripts without changing the section code")
        check(StudyLabels.title("CS-108", language: "en") == nil
              && StudyLabels.title("Lab B-4", language: "fr") == nil,
              "unknown course names do not acquire a guessed subject or number")
        let message = PhotoSortMessage.analyzing("物理", week: 5, count: 7)
        check(message.text { StudyLabels.title($0, language: "en") ?? $0 }.contains("Physics")
              && message.text { StudyLabels.title($0, language: "es") ?? $0 }.contains("Física"),
              "re-render an active classification with the current course label")
        let pastedRows = [
            ("Monday 08:00-09:40 Physics Room A101", 1, "Physics", "A101"),
            ("星期二 08:00-09:40 工程 制图 教室 B203", 2, "工程制图", "B203"),
            ("週三 08:00–09:40 基礎物理 課室 C204", 3, "基礎物理", "C204"),
            ("木曜日 08:00-09:40 英語 Reading 教室 305", 4, "英語 Reading", "305"),
            ("금요일 08:00-09:40 컴퓨터 과학 강의실 101", 5, "컴퓨터 과학", "101"),
            ("Samedi 08:00-09:40 Histoire de l’art Salle B-202", 6, "Histoire de l’art", "B-202"),
            ("Domingo 08:00-09:40 Física aplicada Aula A105", 7, "Física aplicada", "A105"),
            ("Pazartesi 08:00-09:40 Bilgisayar Bilimi Derslik B302", 1, "Bilgisayar Bilimi", "B302")
        ]
        let pasted = await ScheduleImporter.parse(ExtractedDocument(plainText: pastedRows.map { $0.0 }.joined(separator: "\n")))
        check(pasted.drafts.count == pastedRows.count, "pasted weekday, time, title and room")
        for (text, weekday, name, room) in pastedRows {
            check(pasted.drafts.contains { $0.name == name && $0.weekday == weekday && $0.classroom == room
                && $0.startMinutes == 480 && $0.endMinutes == 580 }, "pasted fields: " + text)
        }
        let physics = await ScheduleImporter.parse(ExtractedDocument(plainText: pastedRows[0].0))
        check(physics.previewDrafts.count == 1 && physics.previewDrafts.first?.name == "Physics"
                && physics.previewDrafts.first?.classroom == "A101", "single pasted row in preview")
        let segmented = [1,3,5,7,10,12,14,16]
        let weekLabels: [(String, [Int], ClosedRange<Int>?)] = [
            ("Weeks 1 3", [1,3], nil),
            ("Weeks 3 6 9 12", [3,6,9,12], nil),
            ("第3周 第6周 第9周 第12周", [3,6,9,12], nil),
            ("第1週・第3週・第5週", [1,3,5], nil),
            ("제1,3,5주", [1,3,5], nil),
            ("1주차 3주차 5주차", [1,3,5], nil),
            ("Weeks 1 to 8 (odd)", [1,3,5,7], 1...8),
            ("第1周至第8周（单周）", [1,3,5,7], 1...8),
            ("第3週到第12週（雙週）", [4,6,8,10,12], 3...12),
            ("第1週～第8週(奇数週)", [1,3,5,7], 1...8),
            ("1〜8週（奇数週）", [1,3,5,7], 1...8),
            ("1주차~8주차 (짝수 주)", [2,4,6,8], 1...8),
            ("제1주~제8주(짝수주)", [2,4,6,8], 1...8),
            ("Semaines 1 à 8 (impaires)", [1,3,5,7], 1...8),
            ("Semanas pares 3 a 12", [4,6,8,10,12], 3...12),
            ("1. - 8. haftalar (tek)", [1,3,5,7], 1...8),
            ("Weeks 1–8 (odd), 9–16 (even)", segmented, nil)
        ]
        for (label, weeks, bounds) in weekLabels {
            let selection = International.weekSelection(label)
            let input = "Monday|08:00-09:35|Physics|Room A101|" + label
            let parsed = await ScheduleImporter.parse(ExtractedDocument(plainText: input))
            let draft = parsed.previewDrafts.first
            check(selection?.weeks == weeks && selection?.range == bounds && parsed.previewDrafts.count == 1 &&
                  draft?.weeks == weeks && draft?.weekRange == bounds && draft?.weekday == 1 &&
                  draft?.name == "Physics" && draft?.classroom == "A101" && draft?.canCommit == true,
                  "localized list or range matches editor and preview: " + label)
        }
        check(International.normalized("Room 1 3") == "教室:1 3" &&
              International.normalized("Physics 1 to 3") == "Physics 1 to 3" &&
              International.normalized("Week 13") == "第13周", "week delimiters respect non-week fields and single weeks")
        check(WeeksParser.parse("第3周至第12周（单周）") == [3,5,7,9,11] &&
              WeeksParser.printedRange(in: "第3週〜第12週（單週）") == 3...12,
              "grid week endpoints remain a range even when both units are printed")
        for label in ["Weeks 1 to 31", "Semanas 12 a 3", "제2주~제32주(짝수주)"] {
            let input = "Monday|08:00-09:35|Physics|Room A101|" + label
            let parsed = await ScheduleImporter.parse(ExtractedDocument(plainText: input))
            check(International.weekSelection(label) == nil && parsed.previewDrafts.count == 1 &&
                  parsed.previewDrafts.allSatisfy { !$0.canCommit && !$0.isIncluded },
                  "invalid translated week range requires review: " + label)
        }
        for text in ["第3-12周(单周)", "3–12週(單週)", "Odd weeks 3-12", "第3-12週(奇数週)",
                     "3–12주차(홀수주)", "Semaines impaires 3–12", "Semanas impares 3–12", "Tek haftalar 3–12"] {
            let selected = International.weekSelection(text)
            check(selected?.range == 3...12 && selected?.weeks == [3,5,7,9,11],
                  "localized week editor: " + text)
        }
        let weekRows: [(String, Int, [Int], ClosedRange<Int>?)] = [
            ("周一\t08:00-09:35\tPhysics\t教室 A101\t第3-12周(单周)", 1, [3,5,7,9,11], 3...12),
            ("週二|08:00-09:35|Physics|課室 A101|1–8週(單週)、9–16週(雙週)", 2, segmented, nil),
            ("Wednesday,08:00-09:35,Physics,Room A101,\"Weeks 3,6,9,12\"", 3, [3,6,9,12], nil),
            ("木曜日|08:00-09:35|Physics|教室 A101|第1-8週(奇数週)", 4, [1,3,5,7], 1...8),
            ("금요일|08:00-09:35|Physics|강의실 A101|1-8주차(짝수주)", 5, [2,4,6,8], 1...8),
            ("Samedi|08:00-09:35|Physics|Salle A101|Semaines impaires 3–12", 6, [3,5,7,9,11], 3...12),
            ("Domingo|08:00-09:35|Physics|Aula A101|Semanas pares 2–8", 7, [2,4,6,8], 2...8),
            ("Pazartesi|08:00-09:35|Physics|Derslik A101|Tek haftalar 1–8", 1, [1,3,5,7], 1...8)
        ]
        let mixedWeeks = await ScheduleImporter.parse(ExtractedDocument(plainText: weekRows.map { $0.0 }.joined(separator: "\n")))
        check(mixedWeeks.previewDrafts.count == weekRows.count, "multi-language pasted rows retain independent rules")
        for (text, day, weeks, bounds) in weekRows {
            check(mixedWeeks.previewDrafts.contains {
                $0.name == "Physics" && $0.classroom == "A101" && $0.weekday == day &&
                $0.startMinutes == 480 && $0.endMinutes == 575 && $0.weeks == weeks && $0.weekRange == bounds &&
                $0.canCommit && $0.isIncluded
            }, "mixed week fields: " + text)
        }
        // Rejecting a short title as a person's name used to lose the entire table.
        let historyRows = await ScheduleImporter.parse(ExtractedDocument(plainText: """
        星期一|08:00-09:35|建筑制图|教室 A101|1-30周
        星期四|08:00-09:35|设计史|教室 A104|1-30周
        週五|09:50-11:25|設計史|課室 B205|1-8週(單週)
        星期日|15:30-17:05|程序设计|教室 A107|1-30周
        """))
        let history = historyRows.previewDrafts
        check(history.map(\.name) == ["建筑制图", "设计史", "設計史", "程序设计"] &&
              history.map(\.weekday) == [1, 4, 5, 7] && history.allSatisfy { $0.isIncluded && $0.canCommit },
              "short design history titles keep all pasted rows")
        check(history.contains { $0.name == "设计史" && $0.classroom == "A104" &&
                  $0.startMinutes == 480 && $0.endMinutes == 575 && $0.weeks == Array(1...30) } &&
              history.contains { $0.name == "設計史" && $0.classroom == "B205" && $0.weeks == [1, 3, 5, 7] },
              "short titles preserve clock, room and recurrence in both scripts")
        check(OCRCleanup.looksLikePersonNameOnly("张小史") && OCRCleanup.isBogusCourseName("教师：甲"),
              "a suffix alone cannot turn a name or teacher label into a subject")
        let outOfRange = await ScheduleImporter.parse(ExtractedDocument(plainText: "周二|08:00-09:35|Physics|教室 A101|第31周"))
        check(outOfRange.previewDrafts.count == 1 && outOfRange.previewDrafts.allSatisfy { !$0.canCommit && !$0.isIncluded },
              "out-of-range pasted weeks must not become weekly")
        let csv = """
        Day,Time,Course,Room,Teacher,Weeks
        Friday,08:00-09:35,Monetary Theory,Room A101,Teacher: Tutor A,Weeks 1,3,5
        Friday,08:00-09:35,Monetary Theory,Room A101,Teacher: Tutor B,Weeks 1,3,5
        Friday,08:00-09:35,Monetary Theory,Room A101,Teacher: Tutor B,Weeks 1,3,5
        """
        let parallel = await ScheduleImporter.parse(ExtractedDocument(plainText: csv))
        check(parallel.drafts.count == 2 && Set(parallel.drafts.map(\.teacher)) == ["Tutor A", "Tutor B"] &&
              parallel.drafts.allSatisfy { $0.weekday == 5 && $0.name == "Monetary Theory" &&
                                           $0.classroom == "A101" && $0.weeks == [1,3,5] },
              "CSV headers and unquoted weeks retain distinct teachers and discard true duplicates")
        let headed = await ScheduleImporter.parse(ExtractedDocument(plainText:
            "示例课表\nFriday|08:00-09:35|Monetary Theory|Room A101|Weeks 3-12 (odd)"))
        check(headed.drafts.count == 1 && headed.drafts[0].name == "Monetary Theory" &&
              headed.drafts[0].weekday == 5 && headed.drafts[0].weekRange == 3...12 &&
              headed.drafts[0].weeks == [3,5,7,9,11], "header and parenthesized English parity")
        check(WeeksParser.parse("1-8单周,9-16双周") == segmented &&
              WeeksParser.parse("1-6周(每周)、7-12周(单周)") == [1,2,3,4,5,6,7,9,11] &&
              WeeksParser.customSelection("1-8单周;9-16双周")?.weeks == segmented &&
              WeeksParser.customSelection("1-8单周,12,14,16")?.weeks == [1,3,5,7,12,14,16] &&
              WeeksParser.customSelection("1-8单周,9-36双周") == nil, "each recurrence clause filters its own interval")
        check(WeekdayName.detect(in: "Friday Monetary Theory") == 5 &&
              WeekdayName.detect(in: "Sunday Friends") == 7 && WeekdayName.detect(in: "Monetary Theory") == nil &&
              WeekdayName.detect(in: "明天 2026/12/26") == 6 && WeekdayName.detect(in: "今天 2026-12-26") == 6,
              "weekday headers use the printed date and full day words")
        for line in ["Monday 08:00-09:40 Physics A101", "Monday 09:40-08:00 Physics Room A101",
                     "Monday 08:00-09:40 Room A101", "NotMonday 08:00-09:40 Physics Room A101",
                     "Monday 08:00-09:40 Physics Teacher: Smith Room A101",
                     "Monday 08:00-09:40 Physics Room A101 10:00-11:00 Art Room B202"] {
            check(International.records(line, slots: SharedSettings.periodSlots) == nil, "ambiguous or invalid row: " + line)
        }
        check(!OCRCleanup.looksLikeMergedCourses("法语会话(二) French Conversation (二)"),
              "bilingual title repeating the same level")
        check(OCRCleanup.looksLikeMergedCourses("法语会话(二) French Conversation (三)"),
              "different course levels require review")
        check(OCRCleanup.looksLikeMergedCourses("写作(一) 阅读(一)"),
              "neighbouring course titles require review")
        for title in ["채플", "EF", "Literatur (Fremdsprache) Literature (foreign language)",
                      "ART (En) 视觉艺术 (英文)", "自然 Science"] {
            let course = draft(title, from: 500, to: 560)
            check(course.canCommit && course.needsReview,
                  "preserve bilingual subjects after manual review: \(title)")
        }
        check(OCRCleanup.looksLikeMergedCourses("Maths (A) Physics (B)"),
              "unrelated titles with separate annotations still need review")
        let grid = [
            draft("水利工程造价二", start: 3, end: 4, room: "2313"),
            draft("水利工程造价二", day: 3, start: 1, end: 4, room: "2209"),
        ]
        let alternate = [
            draft("水利工程造价二", room: "2313"),
            draft("水利工程造价二", day: 2, room: "1216"),
            draft("水利工程造价二", day: 2, start: 3, end: 4, room: "1216"),
            draft("水利造价软件应用", day: 5, start: 3, end: 4, room: "2212"),
        ]
        let recovered = ScheduleImporter.fuseCandidates(primary: grid, secondary: alternate)
        check(recovered.count == 6 && Set(recovered.map(\.weekday)) == Set([1, 2, 3, 5]),
              "sparse OCR preserves all six occurrences, including repeated courses on the same day")

        let twoClasses = ScheduleImporter.fuseCandidates(
            primary: [draft("大学英语一", room: "A305")],
            secondary: [draft("大学英语二", room: "A305"), draft("大学英语一", start: 3, end: 4, room: "A305")]
        )
        check(twoClasses.count == 3, "shared room, title prefix, or neighboring periods do not merge classes")

        let merged = ScheduleImporter.fuseCandidates(
            primary: [draft("操作系统 原理")],
            secondary: [draft("操作系统原理", room: "Ａ３０５", teacher: "王芳", weeks: [3, 1])]
        )
        check(merged.count == 1 && merged[0].classroom == "Ａ３０５" && merged[0].teacher == "王芳"
              && Set(merged[0].weeks) == Set([1, 3]), "fills missing fields after normalizing OCR spacing")

        let unknownWeeks = ScheduleImporter.fuseCandidates(
            primary: [draft("工程造价", room: "302")],
            secondary: [draft("工程造价", room: "302", weeks: [1, 3])],
            fillWeeks: false
        )
        check(unknownWeeks.count == 1 && unknownWeeks[0].weeks.isEmpty,
              "rule-primary policy does not adopt unverified AI weeks")

        let odd = draft("工程造价", room: "A305", weeks: [1, 3, 5])
        let even = draft("工程造价", room: "Ａ３０５", weeks: [2, 4, 6])
        let otherRoom = draft("工程造价", room: "A306", weeks: [2, 4, 6])
        let alternating = ScheduleImporter.fuseCandidates(
            primary: [odd, even, otherRoom],
            secondary: [draft("工程造价", room: "a305"), draft("工程造价", room: "A305", weeks: [5, 3, 1])]
        )
        check(alternating.count == 3 && odd.dedupeKey != even.dedupeKey,
              "preserves alternate weeks and rooms without adding an ambiguous weekly duplicate")
        check(odd.dedupeKey == draft("工 程 造 价", room: "Ａ３０５", weeks: [5, 1, 3]).dedupeKey,
              "the deduplication key canonicalizes weeks, room width, and OCR whitespace")

        let periodsWin = ScheduleImporter.fuseCandidates(
            primary: [draft("工程造价", from: 480, to: 580)],
            secondary: [draft("工程造价", start: 3, end: 4, from: 481, to: 581)]
        )
        check(periodsWin.count == 2, "conflicting explicit period pairs cannot be merged by clock time")

        let timed = draft("工程造价", start: 0, end: 0, from: 480, to: 580)
        let periods = draft("工程造价", teacher: "刘老师", from: 485, to: 585)
        let timeMatch = ScheduleImporter.fuseCandidates(primary: [timed],
            secondary: [draft("工程造价", teacher: "刘老师", from: 480, to: 580)])
        check(timeMatch.count == 1 && timeMatch[0].startPeriod == 1 && timeMatch[0].teacher == "刘老师",
              "clock time supplies a fallback when periods are missing")
        let distinctClockRanges = ScheduleImporter.fuseCandidates(primary: [timed], secondary: [periods])
        check(distinctClockRanges.count == 2 && distinctClockRanges.contains { $0.startPeriod == 0 && $0.startMinutes == 480 },
              "a neighboring but different clock range never overwrites an explicit time")
        var custom = draft("环境工程", start: 0, end: 0, from: 507, to: 579)
        custom.complete(with: PeriodTable.defaultSlots, preferPeriods: false)
        check(custom.startPeriod == 0 && custom.startMinutes == 507 && custom.endMinutes == 579 && custom.canCommit,
              "custom clock time remains exact and can be saved without a period")
        var stated = draft("环境工程", start: 1, end: 2, from: 507, to: 579)
        stated.complete(with: PeriodTable.defaultSlots, preferPeriods: true)
        check(stated.startPeriod == 1 && stated.startMinutes == 507 && stated.endMinutes == 579,
              "printed period and printed clock times can coexist")

        let otherTime = draft("工程造价", start: 0, end: 0, from: 600, to: 695)
        check(timed.dedupeKey != otherTime.dedupeKey, "separate clock-only occurrences are not deduplicated")

        // Printed snapshot: real layout geometry is transcribed into a
        // synthetic fixture; no screenshots or personal metadata are stored.
        let printedDays = ["今天", "周二", "周三", "周四", "周五", "周六", "周日"]
        func printedToken(_ text: String, _ x: CGFloat, _ y: CGFloat) -> TextItem {
            TextItem(text: text, rect: CGRect(x: x - 0.02, y: y - 0.006, width: 0.04, height: 0.012), page: 0)
        }
        var printedTokens = [printedToken("第13周 (本周)", 0.12, 0.14)]
        for (i,label) in printedDays.enumerated() {
            let x = 0.145 + Double(i) * 0.128
            printedTokens.append(printedToken(label, x, 0.19))
            printedTokens.append(printedToken("11/\(23+i)", x, 0.21))
        }
        for i in 1...14 { printedTokens.append(printedToken(String(i), 0.052, 0.253 + Double(i-1)*0.0555)) }
        func printCard(_ day: Int, _ period: Int, _ lines: [String]) -> PrintedCourseCard {
            PrintedCourseCard(rect: CGRect(x: 0.083 + Double(day-1)*0.128,
                                           y: 0.229 + Double(period-1)*0.0555,
                                           width: 0.12, height: 0.103), lines: lines)
        }
        var printedCards: [PrintedCourseCard] = []
        for (day,room) in [(1,"2313"),(2,"1216"),(3,"2209")] {
            for start in [1,3] {
                printedCards.append(printCard(day,start,["水利工","程造价","二@" + room.prefix(3),String(room.suffix(1))]))
            }
        }
        printedCards.append(printCard(5,3,["水利造","价软件","应用@2","212"]))
        let beforeImport = SharedSettings.semesterStart
        let printed = await ScheduleImporter.parse(ExtractedDocument(items: printedTokens, printedCards: printedCards))
        check(printed.drafts.count == 7 && printed.drafts.allSatisfy({ $0.weeks == [13] && $0.teacher.isEmpty }),
              "seven printed cards preserve week 13 without guessing teachers")
        let tuesday = printed.drafts.filter { $0.weekday == 2 }
        let correctTuesday = tuesday.map(\.startPeriod).sorted() == [1,3] &&
            tuesday.allSatisfy { $0.classroom == "1216" && $0.endPeriod == $0.startPeriod + 1 }
        check(correctTuesday,
              "two adjacent identical Tuesday cards retain both exact time spans and wrapped room 1216")
        check(SharedSettings.semesterStart == beforeImport && printed.detectedTeachingWeek == 13,
              "importing a historical snapshot does not shift the existing semester")
        let typo = ["工称力", "学", "@5202"]
        let corrected = ["工程力", "学", "@5202"]
        check(OCRTextJoiner.confirmedTitle(in: typo, readings: [typo, corrected, ["工程力学@5202"]]) == corrected &&
              OCRTextJoiner.confirmedTitle(in: ["連筑材", "料", "@7205"],
                  readings: [["連筑材料@7205"], ["建筑材", "料", "@7205"], ["建筑材料@7205"]]) == ["建筑材", "料", "@7205"],
              "prefer repeated same-card readings when a full-page title has a wrong glyph")
        check(OCRTextJoiner.confirmedTitle(in: typo, readings: [typo, corrected, ["工程力学@6202"]]) == typo &&
              OCRTextJoiner.confirmedTitle(in: typo, readings: [typo, typo, corrected, corrected]) == typo,
              "different rooms and tied votes cannot change a title")
        let titleRead = ["水利工", "程造价", "二@121"]
        let cropRead = ["水利工", "程造价", "_@121", "6"]
        let repaired = OCRTextJoiner.recoverRoomSuffix(in: titleRead, readings: [titleRead, cropRead])
        check(repaired == titleRead + ["6"] &&
              OCRTextJoiner.recoverRoomSuffix(in: repaired, readings: [cropRead]) == repaired,
              "combine title and room evidence within one card without doubling the last digit")
        check(OCRTextJoiner.recoverRoomSuffix(in: titleRead, readings: [cropRead, ["@121", "8"]]) == titleRead &&
              OCRTextJoiner.recoverRoomSuffix(in: titleRead, readings: [["@122", "6"]]) == titleRead,
              "reject conflicting suffixes and different room prefixes")
        var clipped = printedCards
        clipped[2].lines = ["水利工", "程造价", "二@121|", "6"]
        clipped[3].lines = ["水利工", "程造价", "二@121"]
        let roomRetry = await ScheduleImporter.parse(ExtractedDocument(items: printedTokens, printedCards: clipped))
        check(roomRetry.drafts.filter { $0.weekday == 2 }.sorted { $0.startPeriod < $1.startPeriod }.map(\.classroom) == ["1216","121"],
              "strip OCR border before a wrapped digit but never borrow digits from an adjacent card")
        var withTeacher = printedCards
        withTeacher[6].lines.append("任课教师：陈晓明")
        let named = await ScheduleImporter.parse(ExtractedDocument(items: printedTokens, printedCards: withTeacher))
        check(named.drafts.first { $0.weekday == 5 }?.teacher == "陈晓明",
              "a printed teacher label on a colored card is preserved")

        let noBanner = await ScheduleImporter.parse(ExtractedDocument(
            items: Array(printedTokens.dropFirst()), printedCards: printedCards))
        check(noBanner.drafts.count == 7 && noBanner.detectedTeachingWeek == nil &&
              noBanner.requiresWeekChoice && noBanner.initialWeekScope == .screenshotWeek,
              "a lost banner cannot collapse separate printed cards or invent a week")
        let noFirst = printedTokens.filter { $0.text != "1" }
        let incomplete = await ScheduleImporter.parse(ExtractedDocument(items: noFirst, printedCards: printedCards))
        check(incomplete.printedCardCount == 7 && incomplete.drafts.count == 4 &&
              incomplete.hasUnlabeledGridCells && incomplete.drafts.allSatisfy {
                  $0.startPeriod == 3 && $0.endPeriod == 4 && $0.weeks == [13]
              }, "flag an incomplete preview if period 1 cannot be read from pixels")
        var rawGrid = printedTokens.filter { !$0.text.contains("/") }
        rawGrid[1].text = "周一"
        for card in printedCards {
            for (line, text) in card.lines.enumerated() {
                rawGrid.append(printedToken(text, card.rect.midX, card.rect.minY + 0.017 + Double(line)*0.021))
            }
        }
        let fallback = await ScheduleImporter.parse(ExtractedDocument(items: rawGrid))
        check(fallback.drafts.map(\.dedupeKey).sorted() == printed.drafts.map(\.dedupeKey).sorted(),
              "text fallback keeps separate @room markers even without any color rectangles")
        check(TeachingWeekDetector.currentWeek(in: "第 13 週 (本週)") == 13 &&
              TeachingWeekDetector.currentWeek(in: "第1-16周") == nil &&
              ImportWeekScope.screenshotWeek.weeks(detectedWeek: 22) == [22],
              "numbered week scope is distinct from ranges and supports late-term weeks")

        let adjacentOdd = draft("工程造价", room: "231", weeks: [1, 3, 5])
        let adjacentEven = draft("工程造价", start: 3, end: 4, room: "2313", weeks: [2, 4, 6])
        let adjacentEvenUnknown = draft("工程造价", start: 3, end: 4, room: "2313")
        let compatible = draft("工程造价", start: 3, end: 4, room: "2313", teacher: "张伟", weeks: [5, 3, 1])
        let slots = PeriodTable.defaultSlots
        check(GridHeuristicParser.mergeAdjacent([adjacentOdd, adjacentEven], slots: slots).count == 2,
              "adjacent grid cells with different week scopes remain separate")
        check(GridHeuristicParser.mergeAdjacent([adjacentOdd, adjacentEvenUnknown], slots: slots).count == 2,
              "an unknown scope does not inherit explicit weeks from a neighboring cell")
        let span = GridHeuristicParser.mergeAdjacent([adjacentOdd, compatible], slots: slots)
        check(span.count == 1 && span[0].endPeriod == 4 && span[0].classroom == "2313" && span[0].teacher == "张伟",
              "matching grid blocks still join and retain the full room and teacher")

        for title in ["水利工程造价", "水利造价软件应用", "操作系统原理", "数字信号处理", "机械制造基础"] {
            check(draft(title).isValid, "app validator retains \(title)")
        }
        check(OCRCleanup.isTeacherStack("王芳陈伟孙丽"), "teacher-list noise is still rejected")

        func token(_ text: String, _ x: CGFloat, _ y: CGFloat) -> TextItem {
            TextItem(text: text, rect: CGRect(x: x - 0.03, y: y - 0.009, width: 0.06, height: 0.018), page: 0)
        }
        let items = [
            token("第1-2节", 0.30, 0.08), token("第3-4节", 0.62, 0.08),
            token("周一", 0.07, 0.23), token("周二", 0.07, 0.41), token("周三", 0.07, 0.59),
            token("水利工程造价", 0.30, 0.21), token("教师：张伟", 0.30, 0.24), token("教一楼302", 0.30, 0.26),
            token("数字信号处理", 0.62, 0.39), token("教师：王芳", 0.62, 0.42), token("教二楼405", 0.62, 0.44),
            token("机械制造基础", 0.30, 0.57), token("教师：李明", 0.30, 0.60), token("教三楼501", 0.30, 0.62),
        ]
        let imported = await ScheduleImporter.parse(ExtractedDocument(items: items)).drafts
        check(imported.contains { $0.name == "水利工程造价" && $0.weekday == 1 && $0.startPeriod == 1
            && $0.endPeriod == 2 && $0.teacher == "张伟" && $0.classroom == "教一楼302" },
              "production screenshot importer retains name, weekday, period, teacher and split-layout room")
        check(imported.contains { $0.name == "数字信号处理" && $0.weekday == 2 && $0.startPeriod == 3
            && $0.classroom == "教二楼405" }, "production importer retains the second weekday's class")
        check(imported.contains { $0.name == "机械制造基础" && $0.weekday == 3 && $0.classroom == "教三楼501" },
              "production importer retains the third weekday's class")

        let oddWeeks = Array(stride(from: 1, through: 19, by: 2))
        let evenWeeks = Array(stride(from: 2, through: 20, by: 2))
        let alternatingGrid = await ScheduleImporter.parse(ExtractedDocument(items: items + [
            token("单周", 0.30, 0.29), token("双周", 0.62, 0.47), token("每周", 0.30, 0.65)
        ]))
        let alternatingPreview = alternatingGrid.previewDrafts
        check(alternatingGrid.initialWeekScope == .autoDetected && alternatingPreview.count == 3 &&
              alternatingPreview.map(\.weeks) == [oddWeeks, evenWeeks, []] &&
              alternatingPreview.allSatisfy { $0.canCommit && $0.isIncluded },
              "plain odd/even labels in a grid retain each course's recurrence through preview")
        check([oddWeeks, evenWeeks, [1, 3, 5, 7], [2, 4, 6, 8]].allSatisfy {
            WeeksParser.parse(WeeksParser.format($0)) == $0
        }, "formatted odd and even weeks survive editing and saving again")
        check(WeeksParser.parse("单周（至 19）") == oddWeeks &&
              WeeksParser.parse("（双周）") == evenWeeks &&
              WeeksParser.parse("1-8周（单周）") == [1, 3, 5, 7] &&
              WeeksParser.parse("单周实验室").isEmpty && WeeksParser.parse("双周@2209").isEmpty,
              "parity labels respect explicit bounds without treating course or room text as labels")

        // Synthetic labels exercise the real importer without storing a user's timetable.
        let printedGrid = [
            token("周日", 0.28, 0.08), token("周一", 0.53, 0.08), token("周二", 0.78, 0.08),
            token("第1-2节", 0.08, 0.26), token("08:00–09:35", 0.08, 0.30),
            token("第3-4节", 0.08, 0.60), token("10:00–11:35", 0.08, 0.64),
            token("基础工程", 0.28, 0.23), token("A101", 0.28, 0.26),
            token("1-16周", 0.28, 0.30), token("（单周）", 0.28, 0.33),
            token("基础工程", 0.53, 0.23), token("A101", 0.53, 0.26), token("1–16週（雙週）", 0.53, 0.31),
            token("高等数学", 0.78, 0.23), token("B105", 0.78, 0.26), token("3–12周 (单)", 0.78, 0.31),
            token("基础工程", 0.53, 0.57), token("A101", 0.53, 0.60), token("第3,6,9,12周", 0.53, 0.65),
        ]
        let bounded = await ScheduleImporter.parse(ExtractedDocument(items: printedGrid)).previewDrafts
        check(bounded.count == 4 && bounded.allSatisfy { $0.canCommit } &&
              bounded.contains { $0.weekday == 7 && $0.weekRange == 1...16 && $0.weeks == [1,3,5,7,9,11,13,15] &&
                  $0.startPeriod == 1 && $0.endPeriod == 2 && $0.startMinutes == 480 && $0.endMinutes == 575 } &&
              bounded.contains { $0.weekday == 1 && $0.startPeriod == 1 && $0.weeks == [2,4,6,8,10,12,14,16] } &&
              bounded.contains { $0.weekday == 2 && $0.weekRange == 3...12 && $0.weeks == [3,5,7,9,11] } &&
              bounded.contains { $0.weekday == 1 && $0.startPeriod == 3 && $0.weeks == [3,6,9,12] && $0.weekRange == nil },
              "Sunday first, wrapped parity, printed times and disjoint weeks stay in their own cells")
        check(WeeksParser.parse("第 1 至 8 周（单周）") == [1,3,5,7] &&
              WeeksParser.parse("３ – １２週（單週）") == [3,5,7,9,11] &&
              WeeksParser.parse("1-16周（每周）") == Array(1...16) &&
              WeeksParser.parse("第1，3，5周") == [1,3,5] &&
              WeeksParser.parse("第2、4、6周") == [2,4,6] &&
              WeeksParser.parse("（第3,6,9,12周）") == [3,6,9,12],
              "numeric and traditional week labels preserve the printed range or exact list")
        check(WeeksParser.customSelection("1-8,10-12")?.weeks == Array(1...8) + [10,11,12] &&
              WeeksParser.customSelection("1 3")?.weeks == [1,3] &&
              WeeksParser.customSelection("第2周 第4周 第6周")?.weeks == [2,4,6] &&
              WeeksParser.customSelection("３ ６\n９ １２")?.weeks == [3,6,9,12] &&
              WeeksParser.customSelection("1 - 8 10-12")?.weeks == Array(1...8) + [10,11,12] &&
              WeeksParser.customSelection("3 - 12 (单周)")?.weeks == [3,5,7,9,11] &&
              WeeksParser.customSelection("单周")?.range == 1...20 &&
              WeeksParser.customSelection("雙週")?.range == 1...20 &&
              WeeksParser.customSelection("3,6,9,12")?.range == nil &&
              WeeksParser.customSelection("3-12")?.range == 3...12 &&
              WeeksParser.customSelection("")?.weeks == [] &&
              ["0", "31", "1-40", "11-3", "2,0", "1,", "1-8(单", "3-12双)", "oops"].allSatisfy { WeeksParser.customSelection($0) == nil },
              "the week editor rejects invalid values instead of saving weekly attendance")
        var unspecified = [draft("基础物理")]
        ScheduleImporter.applyWeekScope(.oddWeeks, detectedWeek: nil, to: &unspecified, overwriteExplicit: true)
        let unboundedWeeks = WeeksParser.selectionRange(unspecified[0].weeks, printed: unspecified[0].weekRange)
        check(unboundedWeeks == 1...20 && WeeksParser.alternating(odd: false, in: unboundedWeeks).last == 20,
              "switching an unbounded odd-week schedule to even weeks retains week twenty")
        var boundedDrafts = [draft("电路分析", weeks: [3,5,7,9,11])]
        boundedDrafts[0].weekRange = 3...12
        ScheduleImporter.applyWeekScope(.evenWeeks, detectedWeek: nil, to: &boundedDrafts, overwriteExplicit: true)
        check(boundedDrafts[0].weeks == [4,6,8,10,12], "switch to even weeks includes the printed upper bound")
        ScheduleImporter.applyWeekScope(.oddWeeks, detectedWeek: nil, to: &boundedDrafts, overwriteExplicit: true)
        check(boundedDrafts[0].weeks == [3,5,7,9,11], "switch back to odd weeks retains the lower bound")

        let fallbackCards = await ScheduleImporter.parse(ExtractedDocument(items: items, printedCards: printedCards))
        check(fallbackCards.printedCardCount == 7 && fallbackCards.drafts.count == 3 &&
              fallbackCards.hasUnlabeledGridCells && fallbackCards.requiresWeekChoice &&
              fallbackCards.initialWeekScope == .screenshotWeek,
              "fallback cannot silently save a partial grid for every week")

        var vertical = [
            token("周一", 0.34, 0.06), token("周二", 0.72, 0.06),
            token("08:00-09:40", 0.06, 0.30), token("10:00-11:40", 0.06, 0.74)
        ]
        for x in [0.34, 0.72] {
            for y in [0.30, 0.74] {
                for (index, glyph) in "建筑工程计量与计价".enumerated() {
                    vertical.append(token(String(glyph), x, y - 0.16 + Double(index) * 0.03))
                }
                vertical += [token("任課教師：王芳", x, y + 0.11),
                             token("地点：A101", x, y + 0.14), token("1-16周", x, y + 0.17)]
            }
        }
        let upright = await ScheduleImporter.parse(ExtractedDocument(items: vertical))
        check(upright.drafts.count == 4 && upright.drafts.allSatisfy {
            $0.name == "建筑工程计量与计价" && $0.teacher == "王芳" &&
            $0.classroom == "A101" && $0.weeks == Array(1...16)
        }, "vertical characters preserve repeated glyphs, labeled fields and weeks")

        // Deliberately omit Tuesday and the middle period label while leaving
        // their fully recognized cells present. Only anchored intersections are safe.
        var partial = [
            token("周一", 0.25, 0.08), token("周三", 0.63, 0.08), token("周四", 0.82, 0.08),
            token("第1-2节", 0.05, 0.27), token("第5-6节", 0.05, 0.77),
        ]
        for (i,x) in [0.25,0.44,0.63,0.82].enumerated() {
            for (j,y) in [0.27,0.52,0.77].enumerated() {
                partial += [
                    token("环境工程", x, y - 0.035), token("教师：刘宁", x, y),
                    token("A\(410 + i*3+j)", x, y + 0.035),
                ]
            }
        }
        let cropped = await ScheduleImporter.parse(ExtractedDocument(items: partial))
        check(cropped.drafts.count == 6 && cropped.hasUnlabeledGridCells &&
              Set(cropped.drafts.map(\.weekday)) == Set([1,3,4]) &&
              Set(cropped.drafts.map(\.startPeriod)) == Set([1,5]),
              "missing weekday and period headers never send hidden cells to neighboring slots")

        var customGrid = [
            token("周一", 0.34, 0.08), token("周二", 0.72, 0.08),
            token("08:27–09:39", 0.05, 0.31), token("11:21–12:48", 0.05, 0.68),
        ]
        for (i,x) in [0.34,0.72].enumerated() {
            for (j,y) in [0.31,0.68].enumerated() {
                customGrid += [
                    token("专业英语", x, y - 0.035), token("教师：周宁", x, y),
                    token("A\(511 + i*2+j)", x, y + 0.035),
                ]
            }
        }
        let timedGrid = await ScheduleImporter.parse(ExtractedDocument(items: customGrid))
        check(timedGrid.drafts.count == 4 && timedGrid.drafts.allSatisfy { $0.startPeriod == 0 && $0.canCommit } &&
              Set(timedGrid.drafts.map(\.startMinutes)) == Set([507,681]) &&
              Set(timedGrid.drafts.map(\.endMinutes)) == Set([579,768]),
              "nonstandard printed clock headers retain exact times, not nearest defaults")

        var campus = SemesterCalendar.calendar
        campus.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let term = ISO8601DateFormatter().date(from: "2026-12-07T00:00:00+08:00")!
        let calendarText = """
        BEGIN:VCALENDAR
        BEGIN:VEVENT
        UID:odd
        SUMMARY:环境经济学
        LOCATION:A611
        DTSTART;TZID=Asia/Shanghai:20261207T082700
        DTEND;TZID=Asia/Shanghai:20261207T093900
        RRULE:FREQ=WEEKLY;INTERVAL=2;COUNT=4
        EXDATE;TZID=Asia/Shanghai:20261221T082700
        END:VEVENT
        BEGIN:VEVENT
        UID:even
        SUMMARY:公共管理学
        LOCATION:B722
        DTSTART:20261214T002700Z
        DTEND:20261214T013900Z
        RRULE:FREQ=WEEKLY;INTERVAL=2;COUNT=3
        END:VEVENT
        BEGIN:VEVENT
        UID:bad-interval
        SUMMARY:无效重复规则
        DTSTART:20261207T002700Z
        DTEND:20261207T013900Z
        RRULE:FREQ=WEEKLY;INTERVAL=0;UNTIL=20261228T002700Z
        END:VEVENT
        END:VCALENDAR
        """
        let importedCalendar = ICSParser.parse(calendarText, calendar: campus, semesterStart: term)
        check(importedCalendar.count == 2 &&
              importedCalendar.contains { $0.name == "环境经济学" && $0.classroom == "A611" &&
                  $0.weeks == [1,5,7] && $0.weekday == 1 && $0.startMinutes == 507 && $0.endMinutes == 579 } &&
              importedCalendar.contains { $0.name == "公共管理学" && $0.weeks == [2,4,6] && $0.startMinutes == 507 },
              "calendar import honors timezone, odd/even weeks, cancelled occurrences and exact time")

        let multiDay = """
        BEGIN:VEVENT
        UID:multi-day
        SUMMARY:通信原理
        LOCATION:C514
        DTSTART;TZID=America/New_York:20261207T120000
        DTEND;TZID=America/New_York:20261207T130000
        RRULE:FREQ=WEEKLY;BYDAY=MO,WE;COUNT=3
        END:VEVENT
        """
        let importedDays = ICSParser.parse(multiDay, calendar: campus, semesterStart: term)
        check(importedDays.count == 2 && importedDays.allSatisfy { $0.startMinutes == 60 && $0.endMinutes == 120 }
              && importedDays.contains { $0.weekday == 2 && $0.weeks == [1,2] }
              && importedDays.contains { $0.weekday == 4 && $0.weeks == [1] },
              "weekly calendar recurrence handles multiple weekdays and timezone crossing midnight")
        let exceptions = """
        BEGIN:VCALENDAR
        BEGIN:VEVENT
        UID:lesson
        RECURRENCE-ID:20260309T080000
        STATUS:CANCELLED
        END:VEVENT
        BEGIN:VEVENT
        UID:lesson
        SUMMARY:Physics
        LOCATION:A101
        DTSTART:20260302T080000
        DTEND:20260302T093500
        RRULE:FREQ=WEEKLY;UNTIL=20260323
        END:VEVENT
        BEGIN:VEVENT
        UID:lesson
        RECURRENCE-ID:20260316T080000
        DTSTART:20260317T100000
        DTEND:20260317T113500
        END:VEVENT
        BEGIN:VEVENT
        UID:other-course
        SUMMARY:Literature
        DTSTART:20260302T080000
        DTEND:20260302T093500
        RRULE:FREQ=WEEKLY;COUNT=4
        END:VEVENT
        END:VCALENDAR
        """
        let march = campus.date(from: DateComponents(year: 2026, month: 3, day: 2))!
        let moved = ICSParser.parse(exceptions, calendar: campus, semesterStart: march)
        check(moved.count == 3 &&
              moved.contains { $0.name == "Physics" && $0.weekday == 1 && $0.weeks == [1,4] } &&
              moved.contains { $0.name == "Physics" && $0.weekday == 2 && $0.weeks == [3] && $0.startMinutes == 600 &&
                               $0.endMinutes == 695 && $0.classroom == "A101" } &&
              moved.contains { $0.name == "Literature" && $0.weeks == [1,2,3,4] },
              "calendar overrides cancel or move only the original UID and date")

        // These positioned text tokens were captured from Apple Vision
        // using generated schedules, not manually idealized bounding boxes.
        do {
            let url = URL(fileURLWithPath: "Tests/Fixtures/ocr-grid-matrix.json")
            let cases = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]] ?? []
            check(cases.count == 13, "loads thirteen captured OCR scenarios")
            for testCase in cases {
                let layout = testCase["layout"] as? String ?? "unknown"
                let raw = testCase["tokens"] as? [[Any]] ?? []
                let items = raw.compactMap { item -> TextItem? in
                    guard item.count == 5, let text = item[0] as? String, let x = item[1] as? Double,
                          let y = item[2] as? Double, let width = item[3] as? Double,
                          let height = item[4] as? Double else { return nil }
                    return TextItem(text: text, rect: CGRect(x: x - width / 2, y: y - height / 2,
                                                            width: width, height: height), page: 0)
                }
                func key(_ name: String, _ teacher: String, _ room: String, _ day: Int, _ start: Int, _ end: Int) -> String {
                    [name, teacher, room.replacingOccurrences(of: " ", with: ""), String(day), String(start), String(end)]
                        .joined(separator: "|")
                }
                let declared = testCase["expected"] as? [[String: Any]]
                let gold = (declared ?? []).compactMap { row -> String? in
                    guard let name = row["name"] as? String, let teacher = row["teacher"] as? String,
                          let room = row["room"] as? String, let day = row["weekday"] as? Int,
                          let start = row["start"] as? Int, let end = row["end"] as? Int else { return nil }
                    return key(name, teacher, room, day, start, end)
                }
                let actual = await ScheduleImporter.parse(ExtractedDocument(items: items)).drafts
                let keys = actual.map { key($0.name, $0.teacher, $0.classroom, $0.weekday, $0.startPeriod, $0.endPeriod) }
                check(!items.isEmpty && declared?.count == gold.count && keys.sorted() == gold.sorted(),
                      "captured \(layout): exact name, teacher, classroom and slot with no false courses")
            }
        } catch {
            check(false, "could not read OCR fixture: \(error)")
        }

        if failures != 0 { exit(1) }
    }
}
