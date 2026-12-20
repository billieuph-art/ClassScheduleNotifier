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
