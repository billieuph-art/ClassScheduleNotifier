import Foundation
import SwiftData
import ImageIO
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// A real, privacy-scrubbed weekly screenshot. Keep image decoding and OCR
/// in the test so neither the week nor the rectangles are supplied as input.
@main struct SnapshotTests {
    static func main() async throws {
        try verifyMerge()
        try verifyMaterialFolders()
        verifyDailyList()
        verifyTimeBands()
        print("Reading weekly screenshot"); fflush(stdout)
        let png = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        #if canImport(UIKit)
        let document = try await TextExtractor.extract(image: UIImage(data: png)!)
        #else
        let document = try await TextExtractor.extract(cgImage: NSBitmapImageRep(data: png)!.cgImage!)
        #endif
        try await verify(document, label: "native")
        // Force the failure mode: the first OCR scan retained just the axes.
        // Recover every course and the week from pixels, with no text hints.
        #if canImport(UIKit)
        let pixels = UIImage(data: png)!.normalizedCGImage()!
        #else
        let pixels = NSBitmapImageRep(data: png)!.cgImage!
        #endif
        let axes = document.items.filter {
            ($0.rect.midY > 0.17 && $0.rect.midY < 0.225) ||
                ($0.rect.midY > 0.225 && $0.rect.midX < 0.08)
        }
        let missingFirst = axes.filter { !($0.rect.midX < 0.08 && $0.text == "1") }
        let recovered = await TextExtractor.readGrid(pixels, items: missingFirst)
        try await verify(recovered, label: "first scan lost period 1, banner and card text")

        let noThird = document.items.filter { !($0.rect.midX < 0.08 && $0.text == "3") }
        var middle = document
        middle.items = await TextExtractor.recoverPeriodLabels(pixels, items: noThird, headerY: 0.19,
                                                               cards: document.printedCards)
        try await verify(middle, label: "missing period 3")
        let blank = CGContext(data: nil, width: pixels.width, height: pixels.height, bitsPerComponent: 8,
                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        blank.setFillColor(gray: 1, alpha: 1)
        blank.fill(CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height))
        let unchanged = await TextExtractor.recoverPeriodLabels(blank.makeImage()!, items: noThird, headerY: 0.19,
                                                               cards: document.printedCards)
        guard unchanged == noThird else {
            print("FAIL: a blank gutter created a period label")
            exit(1)
        }
        print("PASS no period label inferred from an empty crop")

        // Simulate the partial full-frame result: the week banner and the
        // lower Tuesday card are missing, while the other five morning
        // bookings and the Friday booking are still present.
        let partial = document.items.filter { item in
            item.rect.midY > 0.17 &&
                !CGRect(x: 0.21, y: 0.34, width: 0.125, height: 0.105)
                    .contains(CGPoint(x: item.rect.midX, y: item.rect.midY))
        }
        let retry = await TextExtractor.readGrid(pixels, items: partial)
        try await verify(retry, label: "missing week label and Tuesday periods 3–4")

        // A shared photo may be downsampled and JPEG-compressed.
        let source = CGImageSourceCreateWithData(png as CFData, nil)!
        for maxSize in [1792, 1280] {
            try await verifyCompressed(source, maxSize: maxSize)
        }
    }

    private static func verifyDailyList() {
        var cells = [TextItem]()
        func add(_ values: [String], at y: CGFloat) {
            for (i, text) in values.enumerated() {
                cells.append(TextItem(text: text, rect: CGRect(x: 0.02 + CGFloat(i) * 0.19,
                                  y: y, width: 0.16, height: 0.024), page: 0))
            }
        }
        let heading = ["时间段", "课程名", "教师", "教室", "周次"]
        add(["二、星期二"], at: 0.05)
        add(heading, at: 0.10)
        add(["08:00-09:35", "工程力学", "课程组", "D301", "1-8周(单周)"], at: 0.16)
        add(["12:15-13:20", "测量实习", "实验组", "B101", "1-16周"], at: 0.23)
        add(["四、星期四"], at: 0.32)
        add(heading, at: 0.38)
        add(["08:00-09:35", "工程力学", "课程组", "D301", "3-12周(双周)"], at: 0.46)
        let records = PrintedTimetable.completeDailyList(cells)?.schoolRows ?? []
        guard PrintedTimetable.isDailyList(cells), records.map(\.weekday) == [2,2,4],
              records.map(\.weeks) == [[1,3,5,7], Array(1...16), [4,6,8,10,12]],
              records[0].endMinutes == 575, records[2].weekRange == 3...12 else {
            print("FAIL complete daily sections"); exit(1)
        }
        for text in ["二、星期二", "四、星期四", "实验组", "D301", "1-16周", "12:15-13:20"] {
            guard PrintedTimetable.completeDailyList(cells.filter { $0.text != text }) == nil
            else { print("FAIL stopped recovery with an incomplete row"); exit(1) }
        }
        print("PASS daily lists require complete weekdays and all printed columns")
    }

    /// Synthetic edges and text keep the geometry test deterministic across
    /// Vision releases. No personal data or reference screenshots are needed.
    private static func verifyTimeBands() {
        let width = 800, height = 720
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setStrokeColor(gray: 0, alpha: 1)
        context.setLineWidth(2)
        var tokens = [TextItem]()
        func word(_ text: String, _ x: Int, _ y: Int) {
            let rect = CGRect(x: CGFloat(x - 44) / CGFloat(width), y: CGFloat(y - 12) / CGFloat(height),
                              width: 88 / CGFloat(width), height: 24 / CGFloat(height))
            tokens.append(TextItem(text: text, rect: rect, page: 0))
        }
        let sets = [[1,3,5], [2,4,6], [3,6,9,12]]
        for (i, label) in ["周日", "星期一", "週二"].enumerated() {
            let top = 40 + 230 * i
            for (index, tick) in ["08:00", "12:00", "16:00"].enumerated() {
                word(tick, 180 + 235 * index, top)
            }
            word(label, 70, top + 80)
            context.stroke(CGRect(x: 180, y: height - top - 180, width: 235, height: 120))
            word("建筑力学", 297, top + 82)
            word("课程组|B101", 297, top + 114)
            word("（第" + sets[i].map(String.init).joined(separator: "，") + "周）", 297, top + 150)
        }
        let grid = SchoolRules(context.makeImage()!)!
        let rows = PrintedTimetable.timeBands(tokens, grid: grid)?.schoolRows ?? []
        guard rows.map(\.weekday) == [7,1,2], rows.map(\.weeks) == sets,
              rows.allSatisfy({ $0.estimatedTime && $0.startMinutes == 480 && $0.endMinutes == 720 &&
                  $0.startPeriod == 0 && $0.weekRange == nil && $0.canCommit && $0.classroom == "B101" })
        else { print("FAIL daily timeline with sparse weeks"); exit(1) }
        print("PASS timeline uses explicit day labels, original sets and estimated clock bounds")
    }

    @MainActor private static func verifyMaterialFolders() throws {
        let container = try ModelContainer(for: Course.self, StudyMaterial.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let writer = ModelContext(container)
        var physics = CourseDraft(name: "Physics", classroom: "A101", weekday: 1,
                                  startMinutes: 480, endMinutes: 525, weeks: [1,3,5])
        try CourseImportStore.save([physics], major: "Engineering", replacing: true, in: writer)
        let first = try writer.fetch(FetchDescriptor<Course>())[0]
        let firstID = first.id
        first.notes = "Lab"
        writer.insert(StudyMaterial(assetLocalIdentifier: "sample", capturedAt: Date(), week: 3, relativeFilePath: nil,
                                    title: "Motion", summary: "", keywords: [], course: first))
        try writer.save()
        physics.weeks = [2,4,6]
        try CourseImportStore.save([physics], major: "Science", replacing: false, in: writer)
        physics.weeks = [7,9]
        try CourseImportStore.save([physics], major: "Engineering", replacing: false, in: writer)
        let reader = ModelContext(container)
        let saved = try reader.fetch(FetchDescriptor<Course>())
        let notes = try reader.fetch(FetchDescriptor<StudyMaterial>())
        precondition(saved.count == 2 && notes.count == 1)
        precondition(saved.contains { $0.id == firstID && $0.notes == "Lab" && $0.weeks == [1,3,5,7,9] &&
                                     $0.materials.count == 1 && $0.belongsToFolder(named: "Physics", major: "Engineering") })
        precondition(saved.contains { $0.major == "Science" && $0.weeks == [2,4,6] && $0.materials.isEmpty })
        precondition(notes.first?.course?.belongsToFolder(named: "Physics", major: "Science") == false)
        print("PASS same course in two majors keeps independent weeks, notes and study materials")
        var numbered = physics
        numbered.startPeriod = 1
        numbered.endPeriod = 2
        numbered.endMinutes = 575
        numbered.weeks = [1,3,5]
        var timed = numbered
        timed.startPeriod = 0
        timed.endPeriod = 0
        timed.weeks = [7,9]
        for sequence in [[numbered, timed], [timed, numbered]] {
            try CourseImportStore.save(sequence, major: "Engineering", replacing: true, in: writer)
            let merged = try ModelContext(container).fetch(FetchDescriptor<Course>())
            precondition(merged.count == 1 && merged[0].startPeriod == 1 && merged[0].endPeriod == 2 &&
                         merged[0].startMinutes == 480 && merged[0].endMinutes == 575 &&
                         merged[0].weeks == [1,3,5,7,9])
        }
        print("PASS matching clock and period imports keep one course in either order")
    }

    @MainActor private static func verifyMerge() throws {
        let container = try ModelContainer(for: Course.self, StudyMaterial.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let writer = ModelContext(container)
        let weekly = CourseDraft(name: "工程力学", classroom: "A202", weekday: 1,
                                 startMinutes: 500, endMinutes: 560)
        try CourseImportStore.save([weekly], major: "", replacing: true, in: writer)
        var oneWeek = weekly
        oneWeek.weeks = [13]
        oneWeek.teacher = "王老师"
        var later = oneWeek
        later.startMinutes = 630
        later.endMinutes = 720
        var nextWeek = later
        nextWeek.weeks = [14]
        var otherTeacher = later
        otherTeacher.teacher = "李老师"
        var ignored = later
        ignored.isIncluded = false
        ignored.weeks = [15]
        try CourseImportStore.save([oneWeek, later, nextWeek, otherTeacher, ignored],
                                   major: "", replacing: false, in: writer)
        let reader = ModelContext(container)
        let saved = try reader.fetch(FetchDescriptor<Course>())
        guard saved.count == 3,
              saved.contains(where: { $0.startMinutes == 500 && $0.weeks.isEmpty && $0.teacher == "王老师" }),
              saved.contains(where: { $0.startMinutes == 630 && $0.weeks == [13, 14] && $0.teacher == "王老师" }),
              saved.contains(where: { $0.startMinutes == 630 && $0.weeks == [13] && $0.teacher == "李老师" })
        else {
            print("FAIL merging custom times, teachers or weeks")
            exit(1)
        }
        print("PASS merging preserves weekly classes, separate clock times, teachers and selected weeks")

        let odd = CourseDraft(name: "工程基础", classroom: "A101", weekday: 7, startPeriod: 1, endPeriod: 2,
                              startMinutes: 480, endMinutes: 575, weeks: [3,5,7,9,11], weekRange: 3...12)
        var even = odd
        even.weekday = 1
        even.weeks = [4,6,8,10,12]
        var sparse = odd
        sparse.startPeriod = 3
        sparse.endPeriod = 4
        sparse.startMinutes = 600
        sparse.endMinutes = 695
        sparse.weeks = [3,6,9,12]
        sparse.weekRange = nil
        try CourseImportStore.save([odd, even, sparse], major: "", replacing: true, in: writer)
        try CourseImportStore.save([odd, even, sparse], major: "", replacing: false, in: writer)
        let newReader = ModelContext(container)
        let imported = try newReader.fetch(FetchDescriptor<Course>())
        guard imported.count == 3,
              imported.contains(where: { $0.weekday == 7 && $0.startMinutes == 480 && $0.endMinutes == 575 &&
                  $0.weekRange == 3...12 && $0.weeks == odd.weeks }),
              imported.contains(where: { $0.weekday == 1 && $0.weekRange == 3...12 && $0.weeks == even.weeks }),
              imported.contains(where: { $0.startPeriod == 3 && $0.weekRange == nil && $0.weeks == sparse.weeks })
        else { print("FAIL stored week intervals"); exit(1) }
        let calendar = SemesterCalendar.calendar
        let start = calendar.date(from: DateComponents(year: 2026, month: 9, day: 7))!
        let snapshots = imported.map(\.snapshot)
        let slots = PeriodTable.defaultSlots
        let rows = WeekGridRow.rows(for: snapshots, slots: slots)
        guard rows.count == 2, rows[0].label == "1–2", rows[0].startMinutes == 480, rows[0].endMinutes == 575,
              rows[1].label == "3–4", rows[1].startMinutes == 600, rows[1].endMinutes == 695,
              WeekGridRow.rows(for: [], slots: slots).count == slots.count
        else { print("FAIL grid uses default times instead of printed blocks"); exit(1) }
        var other = snapshots[0]
        other.endMinutes += 5
        let conflict = WeekGridRow.rows(for: snapshots + [other], slots: slots)
        other.startPeriod = 0
        other.endPeriod = 0
        let clockOnly = WeekGridRow.rows(for: [other], slots: slots)
        guard !clockOnly.isEmpty, !conflict.isEmpty, (clockOnly + conflict).allSatisfy({ $0.first == 0 })
        else { print("FAIL ambiguous or clock-only schedule invented periods"); exit(1) }
        print("PASS printed grid hours, conflicting periods and unnumbered timelines")
        for offset in 0..<(21 * 7) {
            let date = calendar.date(byAdding: .day, value: offset, to: start)!
            let expected = [odd, even, sparse].filter {
                $0.weekday == offset % 7 + 1 && $0.weeks.contains(offset / 7 + 1)
            }.map(\.startMinutes).sorted()
            let actual = ScheduleQuery.day(date, courses: snapshots, semesterStart: start)
                .map(\.course.startMinutes).sorted()
            guard actual == expected else { print("FAIL schedule at day \(offset)"); exit(1) }
        }
        print("PASS printed intervals and discrete weeks survive save, merge and 21 weeks of daily queries")
    }

    private static func verifyCompressed(_ source: CGImageSource, maxSize: Int) async throws {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: maxSize]
        let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)!
        let jpeg = NSMutableData()
        let destination = CGImageDestinationCreateWithData(jpeg, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, thumb, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { exit(1) }
        #if canImport(UIKit)
        let scaled = try await TextExtractor.extract(image: UIImage(data: jpeg as Data)!)
        #else
        let scaled = try await TextExtractor.extract(cgImage: NSBitmapImageRep(data: jpeg as Data)!.cgImage!)
        #endif
        try await verify(scaled, label: "downsampled JPEG \(maxSize)px")
    }

    @MainActor static func verify(_ document: ExtractedDocument, label: String) async throws {
        let outcome = await ScheduleImporter.parse(document)
        let drafts = outcome.previewDrafts
        let container = try ModelContainer(for: Course.self, StudyMaterial.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let writer = ModelContext(container)
        try CourseImportStore.save(drafts, major: "", replacing: true, in: writer)
        try CourseImportStore.save(drafts, major: "", replacing: false, in: writer)
        let reader = ModelContext(container)
        let saved = try reader.fetch(FetchDescriptor<Course>())
        let expected = [
            "1/1-2 水利工程造价二@2313", "1/3-4 水利工程造价二@2313",
            "2/1-2 水利工程造价二@1216", "2/3-4 水利工程造价二@1216",
            "3/1-2 水利工程造价二@2209", "3/3-4 水利工程造价二@2209",
            "5/3-4 水利造价软件应用@2212",
        ]
        let actual = saved.map { "\($0.weekday)/\($0.startPeriod)-\($0.endPeriod) \($0.name)@\($0.classroom)" }.sorted()
        let fieldsOK = saved.allSatisfy { course in
            let expectedTime = course.startPeriod == 1 ? (530, 620) : (630, 720)
            return course.weeks == [13] && course.teacher.isEmpty &&
                (course.startMinutes, course.endMinutes) == expectedTime &&
                !course.snapshot.occurs(inWeek: 12) && course.snapshot.occurs(inWeek: 13) &&
                !course.snapshot.occurs(inWeek: 14)
        }
        print("snapshot \(label): detected week \(String(describing: outcome.detectedTeachingWeek)), cards \(document.printedCards.count), preview \(drafts.count), SwiftData records \(saved.count)")
        print("result:", actual)
        guard outcome.detectedTeachingWeek == 13, outcome.initialWeekScope == .screenshotWeek, !outcome.hasUnlabeledGridCells,
              outcome.printedCardCount == 7, drafts.count == 7, actual == expected, fieldsOK else {
            print("observations:", TextExtractor.layoutDescription(document.items))
            for card in document.printedCards { print("card", card.rect, card.lines) }
            print("FAIL: week, card boundaries, fields or preview selection")
            exit(1)
        }
        print("PASS weekly screenshot: seven separate blocks, correct rooms, no invented teachers, week 13 only")
        fflush(stdout)
    }
}
