import Foundation
import CoreImage
import PDFKit
#if canImport(UIKit)
import UIKit
#endif
import UniformTypeIdentifiers
import Vision

enum ImportError: LocalizedError {
    case unreadable
    case empty
    case emptyCalendar
    case tooManyPDFPages

    var errorDescription: String? {
        switch self {
        case .unreadable: L.t("无法读取该文件")
        case .empty: L.t("没有识别到任何文字，请换一张更清晰的截图")
        case .emptyCalendar: L.t("这个日历没有可导入的课程。请检查事件时间、周次规则和当前学期设置。")
        case .tooManyPDFPages: L.t("这个 PDF 超过 24 页。请拆成每份不超过 24 页后再导入，避免漏掉后面的课程。")
        }
    }
}

enum TextExtractor {
    static let supportedTypes: [UTType] = [
        .pdf, .image, .png, .jpeg, .heic, .plainText, .commaSeparatedText, .html,
        UTType(filenameExtension: "ics") ?? .calendarEvent,
    ]

    #if canImport(UIKit)
    static func extract(fileAt url: URL) async throws -> ExtractedDocument {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        let type = UTType(filenameExtension: url.pathExtension) ?? .data
        if type.conforms(to: .pdf) {
            return try await extractPDF(url)
        }
        if type.conforms(to: .image) {
            guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else { throw ImportError.unreadable }
            return try await extract(image: image)
        }
        guard let data = try? Data(contentsOf: url) else { throw ImportError.unreadable }
        let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))))
            ?? ""
        if url.pathExtension.lowercased() == "ics" {
            let courses = ICSParser.parse(text)
            guard !courses.isEmpty else { throw ImportError.emptyCalendar }
            return ExtractedDocument(plainText: text, icsCourses: courses)
        }
        if type.conforms(to: .html) {
            return ExtractedDocument(plainText: stripHTML(text))
        }
        return ExtractedDocument(plainText: text)
    }

    static func extract(image: UIImage) async throws -> ExtractedDocument {
        guard let cgImage = image.normalizedCGImage() else { throw ImportError.unreadable }
        return try await extract(cgImage: cgImage)
    }
    #endif

    static func extract(cgImage: CGImage) async throws -> ExtractedDocument {
        var items = try await recognize(cgImage, page: 0)
        if let table = try await PrintedTimetable.extract(cgImage, seed: items) { return table }
        if let table = try await subjectGrid(cgImage, seed: items) { return table }
        if let table = try await ruledWeek(cgImage, seed: items) {return table}
        if let table = try await schoolTable(cgImage, seed: items) {return table}
        items = try await refineSchedule(cgImage, items)
        if let list = courseList(items) { return list }
        let daily = PrintedTimetable.isDailyList(items)
        if !daily { items = await recoverHeaders(cgImage, items: items) }
        // On dense screenshots Vision can drop small text near an
        // edge. Retry overlapping strips and bring their positions back into
        // the original image coordinate system before building the grid.
        let teacherLabels = items.filter { $0.text.contains("教师:") || $0.text.contains("教師:") }.count
        let roomLabels = items.filter {
            $0.text.range(of: #"(?:\b[A-Za-z]-?\d{2,5}\b|(?:楼|樓|馆|館|教室|实验室)\s*\d{2,5})"#,
                         options: .regularExpression) != nil
        }.count
        if (cgImage.height > cgImage.width && items.count >= 30)
            || (teacherLabels >= 8 && roomLabels != teacherLabels) {
            let recovered = await recoverDenseText(cgImage, initial: items, daily: daily)
            if recovered.schoolRows != nil { return recovered }
            items = recovered.items
        }
        // Learn the room line's offset from neighboring teacher/room pairs.
        // Read the missing pixels in isolation, never infer a room number.
        let teachers = items.filter { $0.text.contains("教师:") || $0.text.contains("教師:") }
        let markers = items.filter {
            $0.text.range(of: #"^@\s*[A-Za-z]-?\d{3,5}$"#, options: .regularExpression) != nil
        }
        if markers.count >= 4, teachers.count >= 4 {
            let offsets = markers.compactMap { marker -> CGFloat? in
                let nearby = teachers.filter { abs($0.rect.midX - marker.rect.midX) < 0.035 &&
                    abs($0.rect.midY - marker.rect.midY) < 0.05 }
                guard nearby.count == 1 else { return nil }
                return marker.rect.midY - nearby[0].rect.midY
            }.sorted()
            if offsets.count >= 4 {
                let dy = offsets[offsets.count / 2]
                let w = CGFloat(cgImage.width), h = CGFloat(cgImage.height)
                for teacher in teachers {
                    if Task.isCancelled { break }
                    let x = teacher.rect.midX, y = teacher.rect.midY + dy
                    guard abs(dy) > 0.008 else { continue }
                    let existing = items.filter { abs($0.rect.midX - x) < 0.035 &&
                        abs($0.rect.midY - y) < abs(dy) * 0.55 }
                    if existing.contains(where: {
                        $0.text.range(of: #"^@?\s*[A-Za-z]-?\d{3,5}$"#, options: .regularExpression) != nil
                    }) { continue }
                    var recovered: String?
                    // Alternate scales and language models when the @ glyph
                    // is read as a letter or absorbed into the room code.
                    for scale in [0.60, 0.48, 0.75] {
                        let half = abs(dy) * scale
                        let rect = CGRect(x: (x - 0.055) * w, y: (y - half) * h,
                                          width: 0.11 * w, height: half * 2 * h).integral
                        guard let crop = cgImage.cropping(to: rect),
                              let found = try? await recognize(scale == 0.48 ? crop : magnifyHeader(crop) ?? crop,
                                                               page: 0, codesOnly: scale == 0.60)
                        else { continue }
                        let text = found.sorted { $0.rect.minX < $1.rect.minX }.map(\.text).joined()
                        if let range = text.range(of: #"(?<![A-Za-z0-9])[A-Za-z]-?\d{3,5}$"#, options: .regularExpression) {
                            recovered = String(text[range])
                            break
                        }
                    }
                    guard let recovered else { continue }
                    items.removeAll { existing.contains($0) && $0.text.hasPrefix("@") }
                    items.append(TextItem(text: "@" + recovered,
                        rect: CGRect(x: x - 0.025, y: y - abs(dy) * 0.35, width: 0.05, height: abs(dy) * 0.7), page: 0))
                }
            }
        }
        items = await recoverWeekdayGaps(cgImage, initial: items, page: 0)
        guard !items.isEmpty else { throw ImportError.empty }
        return await readGrid(cgImage, items: items)
    }

    /// Full-frame OCR can lose the blue header and all the white room
    /// markers together. Locate the rectangles independently of both.
    static func readGrid(_ image: CGImage, items: [TextItem]) async -> ExtractedDocument {
        let plain = ExtractedDocument(items: items)
        let headings = items.filter {
            $0.rect.midY < 0.28 && HorizontalGridParser.explicitDayLabel($0.text) != nil
        }
        guard headings.count >= 3 else { return plain }
        let headerY = headings.map(\.rect.midY).sorted()[headings.count / 2]
        let rects = saturatedCardRects(image, below: headerY)
        guard rects.count >= 2 else { return plain }
        let cards = await recognizePrintedCards(image, items: items, rects: rects)
        guard cards.contains(where: { $0.lines.contains { $0.contains("@") || $0.contains("＠") } }) else {
            return plain
        }
        let labeled = await recoverPeriodLabels(image, items: items, headerY: headerY, cards: cards)
        var document = ExtractedDocument(items: labeled, printedCards: cards)
        let heading = items.filter { $0.rect.midY < headerY }
        document.snapshotWeek = TeachingWeekDetector.currentWeek(in: LayoutRows.group(heading)
            .map { $0.map(\.text).joined(separator: " ") }.joined(separator: "\n"))
        if document.snapshotWeek == nil {
            document.snapshotWeek = await readWeekBanner(image, above: headerY)
        }
        return document
    }

    /// Vision sometimes drops a small digit, particularly the first "1".
    /// Use measured spacing only to locate a crop. A label must be read
    /// from the pixels before it can assign a period to a course.
    static func recoverPeriodLabels(_ image: CGImage, items: [TextItem], headerY: CGFloat,
                                    cards: [PrintedCourseCard]) async -> [TextItem] {
        guard let left = cards.map(\.rect.minX).min(), left > 0.02 else { return items }
        let limit = min(left, 0.16)
        let anchors = items.compactMap { item -> (period: Int, x: CGFloat, y: CGFloat)? in
            guard item.rect.midX < limit, item.rect.midY > headerY,
                  let number = Int(item.text.trimmingCharacters(in: .whitespacesAndNewlines)),
                  (1...20).contains(number) else { return nil }
            return (number, item.rect.midX, item.rect.midY)
        }.sorted { $0.y < $1.y }
        guard anchors.count >= 3 else { return items }
        var steps: [CGFloat] = []
        for (a, b) in zip(anchors, anchors.dropFirst()) {
            guard b.period > a.period else { return items }
            steps.append((b.y - a.y) / CGFloat(b.period - a.period))
        }
        let pitch = steps.sorted()[steps.count / 2]
        guard pitch > 0.018, steps.allSatisfy({ abs($0 - pitch) < pitch * 0.20 }) else { return items }

        let x = anchors.map(\.x).sorted()[anchors.count / 2]
        let radius = min(x, limit - x) * 0.90
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard radius * w >= 5 else { return items }
        var recovered = items
        for period in 1...20 where !anchors.contains(where: { $0.period == period }) {
            if Task.isCancelled { break }
            guard let near = anchors.min(by: { abs($0.period - period) < abs($1.period - period) }),
                  abs(near.period - period) <= 2 else { continue }
            let y = near.y + CGFloat(period - near.period) * pitch
            guard y > headerY, cards.contains(where: { $0.rect.minY < y && y < $0.rect.maxY }) else { continue }
            let frame = CGRect(x: (x - radius) * w, y: (y - 0.45 * pitch) * h,
                               width: 2 * radius * w, height: 0.90 * pitch * h).integral
                .intersection(CGRect(x: 0, y: 0, width: w, height: h))
            guard !frame.isNull, let tile = image.cropping(to: frame) else { continue }
            for input in [tile, magnifyHeader(tile)].compactMap({ $0 }) {
                guard let seen = try? await recognize(input, page: 0, codesOnly: true),
                      var label = seen.first(where: { $0.text == String(period) }) else { continue }
                label.rect = CGRect(x: (frame.minX + label.rect.minX * frame.width) / w,
                                    y: (frame.minY + label.rect.minY * frame.height) / h,
                                    width: label.rect.width * frame.width / w,
                                    height: label.rect.height * frame.height / h)
                guard abs(label.rect.midY - y) < pitch * 0.2 else { continue }
                recovered.append(label)
                break
            }
        }
        return recovered
    }

    /// Only a printed, numbered week can set the scope. Do not use the
    /// device's date or a number from a classroom as a substitute.
    private static func readWeekBanner(_ image: CGImage, above headerY: CGFloat) async -> Int? {
        let width = CGFloat(image.width), bottom = CGFloat(image.height) * headerY
        guard bottom > 20 else { return nil }
        for frame in [
            CGRect(x: 0, y: bottom * 0.45, width: width, height: bottom * 0.5),
            CGRect(x: 0, y: 0, width: width, height: bottom * 0.96)
        ] {
            if Task.isCancelled { break }
            guard let banner = image.cropping(to: frame.integral) else { continue }
            for crop in [banner, printedCardContrast(banner)].compactMap({ $0 }) {
                guard let tokens = try? await recognize(crop, page: 0) else { continue }
                for line in LayoutRows.group(tokens) {
                    let text = line.map(\.text).joined()
                    if let week = TeachingWeekDetector.currentWeek(in: text) { return week }
                }
            }
        }
        return nil
    }

    private static func recognizePrintedCards(_ image: CGImage, items: [TextItem], rects: [CGRect]) async -> [PrintedCourseCard] {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        func lines(_ tokens: [TextItem]) -> [String] {
            LayoutRows.group(tokens).map { $0.map(\.text).joined() }
        }
        func score(_ lines: [String]) -> Int {
            let joined = OCRTextJoiner.join(lines)
            guard let at = joined.firstIndex(of: "@") else { return 0 }
            let titleLength = joined[..<at].filter(\.isLetter).count
            let numberLength = joined[joined.index(after: at)...].prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }.count
            guard titleLength >= 2, numberLength >= 3 else { return 0 }
            return titleLength * 3 + min(numberLength, 5) + min(lines.count, 5)
        }
        func shortCode(_ candidate: [String]) -> Bool {
            OCRTextJoiner.join(candidate).range(of: #"@[A-Za-z0-9-]{4,}"#, options: .regularExpression) == nil
        }
        var cards: [PrintedCourseCard] = []
        for rect in rects {
            if Task.isCancelled { break }
            let pixels = CGRect(x: rect.minX * width, y: rect.minY * height,
                                width: rect.width * width, height: rect.height * height).integral
                .intersection(CGRect(x: 0, y: 0, width: width, height: height))
            guard let crop = image.cropping(to: pixels) else { continue }
            var candidates = [lines(items.filter {
                $0.rect.width <= rect.width * 1.12 &&
                rect.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY))
            })]
            // White text on pastel cards can disappear from Vision. Read it
            // again as dark text on a padded white canvas, independent of color.
            let enhanced = printedCardContrast(crop)
            if let contrast = enhanced,
               let recognized = try? await recognize(magnifyHeader(contrast) ?? contrast, page: 0) {
                candidates.append(lines(recognized))
            }
            // A marker ending in three digits can already score well even
            // when a wrapped last digit was missed. Compare the original
            // crop too; only this card may supply the extra digit.
            let shortRoom = candidates.allSatisfy(shortCode)
            if shortRoom || (candidates.map(score).max() ?? 0) < 23 ||
                candidates.contains(where: { $0.contains(where: { $0.hasPrefix("@") }) }),
               let recognized = try? await recognize(magnifyHeader(crop) ?? crop, page: 0) {
                candidates.append(lines(recognized))
            }
            if shortRoom, let contrast = enhanced, candidates.allSatisfy(shortCode),
               let seen = try? await recognize(contrast, page: 0) {
                candidates.append(lines(seen))
            }
            var selected = candidates.max { score($0) < score($1) } ?? []
            selected = OCRTextJoiner.recoverRoomSuffix(in: selected, readings: candidates)
            // Vision may read a wrapped line as "@220" in one pass and
            // "二@220" in another. Recover the actual missing glyph only
            // from this same card and the exact same printed room fragment.
            if let marker = selected.firstIndex(where: { $0.hasPrefix("@") && $0.count >= 2 }), marker > 0 {
                let suffix = selected[marker]
                let evidence = Set(candidates.flatMap { $0 }.compactMap { line -> String? in
                    guard line.hasSuffix(suffix), line.count == suffix.count + 1,
                          let char = line.first, char.unicodeScalars.allSatisfy({ (0x3400...0x9FFF).contains($0.value) })
                    else { return nil }
                    return line
                })
                if evidence.count == 1, let complete = evidence.first { selected[marker] = complete }
            }
            if let room = selected.last, room.hasPrefix("@"), selected.count >= 2 {
                let readings = Set(candidates.map { OCRTextJoiner.join($0) }.filter { $0.hasSuffix(room) })
                if readings.count > 1, !shortRoom, let contrast = enhanced {
                    // Different scale and polarity provide another check
                    // without borrowing a course name from another day.
                    for tile in [contrast, crop] where !Task.isCancelled {
                        if let seen = try? await recognize(tile, page: 0) {
                            candidates.append(lines(seen))
                        }
                    }
                }
                selected = OCRTextJoiner.confirmedTitle(in: selected, readings: candidates)
            }
            cards.append(PrintedCourseCard(rect: rect, lines: selected))
        }
        return cards
    }

    private static func printedCardContrast(_ image: CGImage) -> CGImage? {
        let w = image.width, h = image.height
        guard w > 8, h > 8, w * h <= 1_500_000,
              let source = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                     bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let rgb = source.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        source.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let border = max(12, w / 8), ow = w + 2 * border, oh = h + 2 * border
        var gray = Data(repeating: 255, count: ow * oh)
        var brightness = [Int](repeating: 0, count: 32)
        func light(_ i: Int) -> Int {
            (Int(rgb[i*4]) + Int(rgb[i*4+1]) * 2 + Int(rgb[i*4+2])) / 4
        }
        for y in (h/8)..<(h-h/8) {
            for x in (w/16)..<(w-w/16) { brightness[light(y*w+x)/8] += 1 }
        }
        let bg = (brightness.indices.max(by: { brightness[$0] < brightness[$1] }) ?? 23) * 8 + 4
        // Decide polarity from the visible ink, not a particular theme.
        let dark = brightness.prefix(max(0, (bg-50)/8)).reduce(0,+)
        let bright = brightness.suffix(max(0, 31 - (bg+24)/8)).reduce(0,+)
        let whiteInk = bright >= dark
        gray.withUnsafeMutableBytes { buffer in
            guard let out = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for y in 2..<(h-2) {
                for x in 2..<(w-2) {
                    let sample = light(y*w+x)
                    let delta = whiteInk ? sample - bg : bg - sample
                    let adjusted = max(0, min(255, (delta - 10) * 8))
                    out[(y+border)*ow+x+border] = UInt8(255-adjusted)
                }
            }
        }
        guard let provider = CGDataProvider(data: gray as CFData) else { return nil }
        return CGImage(width: ow, height: oh, bitsPerComponent: 8, bitsPerPixel: 8,
                       bytesPerRow: ow, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Detect filled cards without depending on a particular school palette.
    /// Geometry is only used later if labeled weekday/period axes independently
    /// validate the bounds, and the crop contains actual course-room text.
    private static func saturatedCardRects(_ image: CGImage, below headerY: CGFloat) -> [CGRect] {
        let w = min(360, image.width), h = Int(Double(image.height) * Double(w) / Double(image.width))
        guard h > 0, h <= 1080,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var mask = Array(repeating: false, count: w * h)
        for i in mask.indices {
            let r = bytes[4*i], g = bytes[4*i+1], b = bytes[4*i+2]
            mask[i] = max(r, max(g,b)) >= 115 && Int(max(r,max(g,b))) - Int(min(r,min(g,b))) >= 47
        }
        var result: [CGRect] = []
        for index in mask.indices where mask[index] {
            var todo = [index], cursor = 0
            mask[index] = false
            var x0 = index % w, x1 = x0, y0 = index / w, y1 = y0
            while cursor < todo.count {
                let n = todo[cursor]; cursor += 1
                let x = n % w, y = n / w
                x0 = min(x0,x); x1 = max(x1,x); y0 = min(y0,y); y1 = max(y1,y)
                func offer(_ next: Int) {
                    if mask[next] { mask[next] = false; todo.append(next) }
                }
                if x > 0 { offer(n-1) }; if x+1 < w { offer(n+1) }
                if y > 0 { offer(n-w) }; if y+1 < h { offer(n+w) }
            }
            let dx = x1 - x0 + 1, dy = y1 - y0 + 1
            let rw = CGFloat(dx) / CGFloat(w), rh = CGFloat(dy) / CGFloat(h)
            guard CGFloat(y0) / CGFloat(h) > headerY, (0.065...0.23).contains(rw), (0.022...0.45).contains(rh),
                  todo.count * 100 >= dx * dy * 70 else { continue }
            result.append(CGRect(x: CGFloat(x0)/CGFloat(w), y: CGFloat(y0)/CGFloat(h), width: rw, height: rh))
            if result.count > GridHeuristicParser.maximumPrintedCards { return [] }
        }
        return result
    }

    /// Retry a cropped region between visible weekday labels. The geometry
    /// only tells us where to look: a missing day is never created unless
    /// Vision reads its actual printed label inside that region.
    private static func recoverWeekdayGaps(_ image: CGImage, initial: [TextItem], page: Int) async -> [TextItem] {
        let known = initial.compactMap { item in
            HorizontalGridParser.explicitDayLabel(item.text.trimmingCharacters(in: .whitespacesAndNewlines))
                .map { ($0, item.rect) }
        }.sorted { $0.0 < $1.0 }
        guard known.count >= 3, Set(known.map(\.0)).count == known.count else { return initial }
        let first = known[0].1, last = known[known.count - 1].1
        let dx = last.midX - first.midX, dy = last.midY - first.midY
        let across = dx >= 0.24 && abs(dy) < 0.15 && first.midY < 0.30 && last.midY < 0.30
        let down = dy >= 0.24 && abs(dx) < 0.15 && first.midX < 0.24 && last.midX < 0.24
        guard across != down else { return initial }
        func axis(_ r: CGRect) -> CGFloat { across ? r.midX : r.midY }
        guard zip(known, known.dropFirst()).allSatisfy({ axis($0.1) < axis($1.1) }) else { return initial }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        var out = initial
        // A missing first/last label has no pair of enclosing anchors.
        // Extrapolate search regions only. Never emit a synthetic weekday.
        var bounds = known
        let firstDay = known[0].0, lastDay = known[known.count - 1].0
        let span = CGFloat(lastDay - firstDay)
        if firstDay > 1 {
            let offset = -CGFloat(firstDay) / span
            bounds.insert((0, first.offsetBy(dx: dx * offset, dy: dy * offset)), at: 0)
        }
        if lastDay < 7 {
            let offset = CGFloat(8 - lastDay) / span
            bounds.append((8, last.offsetBy(dx: dx * offset, dy: dy * offset)))
        }
        for (left, right) in zip(bounds, bounds.dropFirst()) where right.0 > left.0 + 1 {
            let distance = axis(right.1) - axis(left.1)
            let spacing = distance / CGFloat(right.0 - left.0)
            guard spacing > 0.045 else { continue }
            for day in (left.0 + 1)..<right.0 {
                if Task.isCancelled { return out }
                let fraction = CGFloat(day - left.0) / CGFloat(right.0 - left.0)
                let x = left.1.midX + (right.1.midX - left.1.midX) * fraction
                let y = left.1.midY + (right.1.midY - left.1.midY) * fraction
                guard (0...1).contains(x), (0...1).contains(y) else { continue }
                let width = across ? min(spacing * 0.84, 0.13) : min(max(left.1.width, right.1.width) * 2.5, 0.13)
                let height = across ? min(max(left.1.height, right.1.height) * 2.7, 0.10) : min(spacing * 0.84, 0.13)
                let crop = CGRect(x: (x - width / 2) * w, y: (y - height / 2) * h,
                                  width: width * w, height: height * h).integral.intersection(full)
                guard !crop.isNull, let tile = image.cropping(to: crop) else { continue }
                let input = magnifyHeader(tile) ?? tile
                guard let seen = try? await recognize(input, page: page),
                      var actual = seen.first(where: {
                          HorizontalGridParser.explicitDayLabel($0.text.trimmingCharacters(in: .whitespacesAndNewlines)) == day
                      }) else { continue }
                actual.rect = CGRect(x: (crop.minX + actual.rect.minX * crop.width) / w,
                                     y: (crop.minY + actual.rect.minY * crop.height) / h,
                                     width: actual.rect.width * crop.width / w,
                                     height: actual.rect.height * crop.height / h)
                let position = axis(actual.rect)
                guard abs(position - (across ? x : y)) < spacing * 0.42 else { continue }
                out.append(actual)
            }
        }
        if across, known.contains(where: { item in item.0 > known[0].0 &&
                !known.contains(where: { $0.0 == item.0 - 1 }) }),
           let rescanned = await straightenWeekdayRow(image, first: first, last: last, page: page, original: out) {
            return rescanned
        }
        return OCRCleanup.dedupeItems(out)
    }

    private static func magnifyHeader(_ image: CGImage) -> CGImage? {
        let factor = min(4, max(1, 960 / max(image.width, image.height)))
        guard factor > 1,
              let ctx = CGContext(data: nil, width: image.width * factor, height: image.height * factor,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        return ctx.makeImage()
    }

    private static func straightenWeekdayRow(_ image: CGImage, first: CGRect, last: CGRect,
                                              page: Int, original: [TextItem]) async -> [TextItem]? {
        // CI coordinates have a bottom-left origin, so a positive tilt in
        // the OCR top-left coordinates is countered by a positive CI rotation.
        let rise = (last.midY - first.midY) * CGFloat(image.height)
        let run = (last.midX - first.midX) * CGFloat(image.width)
        let angle = atan2(rise, run)
        guard abs(angle) >= 0.023, abs(angle) <= 0.22, !Task.isCancelled else { return nil }
        let rotated = CIImage(cgImage: image).transformed(by: CGAffineTransform(rotationAngle: angle))
        let canvas = rotated.extent.integral
        let background = CIImage(color: .white).cropped(to: canvas)
        guard let straight = CIContext().createCGImage(rotated.composited(over: background), from: canvas),
              let recognized = try? await recognize(straight, page: page),
              recognized.count * 10 >= original.count * 9 else { return nil }
        func labels(_ items: [TextItem]) -> Set<Int> {
            Set(items.compactMap { HorizontalGridParser.explicitDayLabel($0.text.trimmingCharacters(in: .whitespacesAndNewlines)) })
        }
        let existing = labels(original), rescanned = labels(recognized)
        // Only substitute the new coordinate system if it reads strictly
        // more weekday evidence and preserves every already-visible header.
        return rescanned.isStrictSuperset(of: existing) ? recognized : nil
    }

    private static func recoverDenseText(_ image: CGImage, initial: [TextItem], daily: Bool) async -> ExtractedDocument {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        var regions = [
            CGRect(x: 0, y: 0, width: w, height: h * 0.44),
            CGRect(x: 0, y: h * 0.28, width: w, height: h * 0.44),
            CGRect(x: 0, y: h * 0.56, width: w, height: h * 0.44),
        ]
        if h > w * 1.35 {
            // Weekday/time headings in a tall agenda often sit in a narrow
            // gutter; read it separately from wider adjacent course cards.
            regions += [
                CGRect(x: 0, y: 0, width: w * 0.35, height: h * 0.57),
                CGRect(x: 0, y: h * 0.43, width: w * 0.35, height: h * 0.57),
            ]
        }
        var output = initial
        for region in regions {
            if Task.isCancelled { break }
            let crop = region.integral.intersection(full)
            guard let image = image.cropping(to: crop),
                  let found = try? await recognize(image, page: 0) else { continue }
            for var item in found {
                // Ignore partial lines touching an artificial crop edge.
                guard (crop.minY == 0 || item.rect.minY > 0.025),
                      (crop.maxY == h || item.rect.maxY < 0.975),
                      (crop.maxX == w || item.rect.maxX < 0.95) else { continue }
                item.rect = CGRect(x: (crop.minX + item.rect.minX * crop.width) / w,
                                   y: (crop.minY + item.rect.minY * crop.height) / h,
                                   width: item.rect.width * crop.width / w,
                                   height: item.rect.height * crop.height / h)
                let overlap = output.indices.filter { i in
                    let old = output[i].rect
                    let shared = old.intersection(item.rect)
                    return !shared.isNull && shared.width > min(old.width, item.rect.width) * 0.67
                        && shared.height > min(old.height, item.rect.height) * 0.67
                }
                if overlap.isEmpty {
                    output.append(item)
                } else if overlap.count == 1, let i = overlap.first,
                          item.confidence > output[i].confidence + 0.12,
                          item.rect.width >= output[i].rect.width * 0.8,
                          item.text.count >= output[i].text.count {
                    // Don't concatenate competing spellings or overwrite a
                    // full-image line with a shorter fragment of that line.
                    output[i] = item
                }
            }
            if daily, let complete = PrintedTimetable.completeDailyList(OCRCleanup.dedupeItems(output)) {
                return complete
            }
        }
        return ExtractedDocument(items: OCRCleanup.dedupeItems(output))
    }

    #if canImport(UIKit)
    /// PDF 同时读取文字层，并把每页渲染成图片做 OCR 以保留表格布局（扫描版 PDF 也能识别）。
    private static func extractPDF(_ url: URL) async throws -> ExtractedDocument {
        guard let pdf = PDFDocument(url: url) else { throw ImportError.unreadable }
        guard pdf.pageCount <= 24 else { throw ImportError.tooManyPDFPages }
        var document = ExtractedDocument()
        var texts: [String] = []
        for index in 0..<pdf.pageCount {
            try Task.checkCancellation()
            guard let page = pdf.page(at: index) else { continue }
            if let text = page.string, !text.isEmpty { texts.append(text) }
            let bounds = page.bounds(for: .mediaBox)
            let scale = max(1, 2400 / max(bounds.width, bounds.height))
            let image = page.thumbnail(of: CGSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox)
            let native = positionedPDFText(page, index: index)
            if let cg = image.cgImage {
                let initial = try await recognize(cg, page: index)
                let optical = await recoverWeekdayGaps(cg, initial: initial, page: index)
                document.items += preferPDFText(native, adding: optical)
            } else {
                document.items += native
            }
        }
        document.plainText = texts.joined(separator: "\n")
        if document.items.isEmpty && document.plainText.isEmpty { throw ImportError.empty }
        return document
    }

    /// A selectable PDF contains the characters exactly as written, together
    /// with their page coordinates. Split lines at large visual gaps so PDFKit
    /// joining cells on the same row doesn't erase the weekday columns.
    private static func positionedPDFText(_ page: PDFPage, index: Int) -> [TextItem] {
        guard page.rotation == 0, let value = page.string else { return [] }
        let string = value as NSString
        let bounds = page.bounds(for: .mediaBox)
        // A bounded fallback for unusual PDFs with huge/hidden text layers.
        guard string.length <= 8_000, bounds.width > 0, bounds.height > 0 else { return [] }
        var runs: [TextItem] = []
        var text = ""
        var box = CGRect.null
        var previous = CGRect.null
        var pendingSpace = false
        func flush() {
            if !text.isEmpty, !box.isNull {
                let x = (box.minX - bounds.minX) / bounds.width
                let y = 1 - (box.maxY - bounds.minY) / bounds.height
                let rect = CGRect(x: x, y: y, width: box.width / bounds.width, height: box.height / bounds.height)
                if rect.midX >= 0, rect.midX <= 1, rect.midY >= 0, rect.midY <= 1 {
                    runs.append(TextItem(text: text, rect: rect, page: index))
                }
            }
            text = ""
            box = .null
            previous = .null
            pendingSpace = false
        }
        var offset = 0
        while offset < string.length {
            let range = string.rangeOfComposedCharacterSequence(at: offset)
            offset = NSMaxRange(range)
            let character = string.substring(with: range)
            if character.rangeOfCharacter(from: .newlines) != nil { flush(); continue }
            if character.trimmingCharacters(in: .whitespaces).isEmpty { pendingSpace = true; continue }
            guard let selection = page.selection(for: range) else { continue }
            let glyph = selection.bounds(for: page)
            guard glyph.width > 0, glyph.height > 0, !glyph.isNull else { continue }
            if !previous.isNull {
                let size = max(glyph.height, previous.height)
                if abs(glyph.midY - previous.midY) > size * 0.55
                    || glyph.minX < previous.minX - size * 0.35
                    || glyph.minX - previous.maxX > size * 1.25 {
                    flush()
                }
            }
            if pendingSpace && !text.isEmpty { text += " " }
            text += character
            box = box.union(glyph)
            previous = glyph
            pendingSpace = false
        }
        flush()
        return OCRCleanup.dedupeItems(runs)
    }

    private static func preferPDFText(_ native: [TextItem], adding optical: [TextItem]) -> [TextItem] {
        guard native.count >= 4 else { return optical.isEmpty ? native : optical }
        let extra = optical.filter { read in
            !native.contains { original in
                let common = original.rect.intersection(read.rect)
                guard !common.isNull else { return false }
                let minimumWidth = min(original.rect.width, read.rect.width)
                let minimumHeight = min(original.rect.height, read.rect.height)
                return common.width >= minimumWidth * 0.53 && common.height >= minimumHeight * 0.51
            }
        }
        return OCRCleanup.dedupeItems(native + extra)
    }

    #endif

    /// Re-read only timetables that have clock anchors. The interface language
    /// is never a hint. Every alternative must have evidence at the same position.
    private static func refineSchedule(_ image: CGImage, _ initial: [TextItem]) async throws -> [TextItem] {
        func matches(_ s: String, _ regex: String) -> Bool {
            s.range(of: regex, options: .regularExpression) != nil
        }
        let clocks = initial.filter { matches($0.text, #"^\d{1,2}:\d\d\s*[-–—~]\s*\d{1,2}:\d\d$"#) }
        guard clocks.count >= 2 else { return initial }
        let source = initial.map(\.text).joined(separator: "\n")
        let japanese = matches(source, #"曜日|担当|[ぁ-ゖァ-ヺ]"#)
        let korean = matches(source, #"[가-힣]"#)
        let turkish = matches(source, #"(?i)derslik|öğretmen|çarşamba|perşembe|[şğİı]"#)
        let latin = matches(source, #"\p{Latin}{3,}"#)
        let chinese = matches(source, #"星期|[周週][一二三四五六日天]|教[师師]"#)
        let agenda = clocks.count >= 3 && clocks.allSatisfy { $0.rect.midX < 0.4 } &&
            Set(clocks.map(\.text)).count < clocks.count
        let height = CGFloat(image.height), width = CGFloat(image.width)
        var items = initial
        func day(_ text: String) -> Int? {
            HorizontalGridParser.explicitDayLabel(International.normalized(text))
        }
        func field(_ s: String) -> String? {
            let text = International.normalized(s)
            guard text.hasPrefix("教师:") else { return nil }
            return String(text.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        }
        func value(_ s: String) -> String? {
            guard let colon = s.firstIndex(of: ":") else { return nil }
            return s[s.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        func similar(_ a: CGRect, _ b: CGRect) -> Bool {
            let overlap = a.intersection(b)
            return !overlap.isNull && overlap.height > min(a.height,b.height)*0.48 &&
                overlap.width > min(a.width,b.width)*0.48 && abs(a.midX-b.midX) < max(a.width,b.width)*0.4
        }
        func index(_ item: TextItem) -> Int? {
            items.firstIndex { similar($0.rect,item.rect) }
        }
        func scaled(_ factor: Double, source: CGImage? = nil) -> CGImage? {
            let input = source ?? image
            let w = Int(Double(input.width)*factor), h = Int(Double(input.height)*factor)
            guard w > 0, h > 0, w <= 4800, h <= 4800,
                  let ctx = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
                                      space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
            else {return nil}
            ctx.interpolationQuality = .high
            ctx.draw(input,in:CGRect(x:0,y:0,width:w,height:h))
            return ctx.makeImage()
        }
        func literal(_ input: CGImage, _ tag: String) async throws -> [TextItem] {
            try Task.checkCancellation()
            return (try? await read(input,page:0,codesOnly:false,preference:[tag],auto:false,literal:true)) ?? []
        }
        func cropText(_ item: TextItem, _ tag: String, scale: Double = 1) async throws -> String? {
            let box = item.rect.applying(CGAffineTransform(scaleX:width,y:height))
            let pad = min(10, max(4,round(box.height/3)))
            guard let crop = image.cropping(to:box.insetBy(dx:-pad-2,dy:-pad).integral) else {return nil}
            guard let input = scale == 1 ? crop : scaled(scale, source: crop) else { return nil }
            let local = try await literal(input, tag)
            return local.count == 1 ? local[0].text : nil
        }
        func fold(_ s: String) -> String {
            s.folding(options:[.caseInsensitive,.diacriticInsensitive],locale:Locale(identifier:"en_US_POSIX"))
                .replacingOccurrences(of:"ı",with:"i").replacingOccurrences(of:" ",with:"")
        }
        func accentCount(_ s: String) -> Int {
            s.decomposedStringWithCanonicalMapping.unicodeScalars.filter {
                CharacterSet.nonBaseCharacters.contains($0) || $0 == "ı"
            }.count
        }
        func richer(_ proposed: String, _ old: String) -> Bool {
            fold(proposed) == fold(old) && accentCount(proposed) > accentCount(old)
        }
        func acceptHeader(_ item: TextItem) {
            guard day(item.text) != nil, item.text.count >= 2,
                  item.rect.midX < 0.31 || item.rect.midY < 0.31 else {return}
            if let i = index(item) {
                if day(items[i].text) == nil && items[i].text.count <= item.text.count+1 {items[i] = item}
            } else {items.append(item)}
        }

        // Read labels and values independently when Vision assigns the
        // script of an entire line to just one side of its colon.
        if japanese || korean {
            let primary = japanese ? "ja-JP" : "ko-KR"
            let native = try await literal(image,primary)
            let smaller = japanese ? scaled(0.84) : nil
            var second = [TextItem]()
            if let smaller { second = try await literal(smaller,primary) }
            for token in native + second {
                acceptHeader(token)
                if index(token) != nil || token.rect.midX < 0.22 || token.rect.midY < 0.12 {continue}
                if japanese && matches(token.text,#"^[\p{Han}ぁ-ゖァ-ヺー]{2,}$"#) &&
                     token.confidence >= 0.5 && day(token.text) == nil {
                    items.append(token)
                }
            }
            // Some short Japanese subjects contain only kanji. A multilingual
            // pass can read them as unrelated Chinese characters. Require a
            // Japanese header and independent confirmation from the line crop.
            if japanese && matches(source, #"曜日|担当教員"#) {
                for token in native where matches(token.text, #"^\p{Han}{2,12}$"#) {
                    guard let i = index(token), items[i].text != token.text,
                          items[i].text.count == token.text.count,
                          matches(items[i].text, #"^\p{Han}+$"#),
                          day(items[i].text) == nil, day(token.text) == nil,
                          try await cropText(token, primary) == token.text else { continue }
                    items[i] = token
                }
            }
            let teachers = items.compactMap { field($0.text) }
            let roomCount = items.filter { International.normalized($0.text).hasPrefix("教室:") }.count
            let suspect = teachers.contains { matches($0,#"[\d*#]|^[A-Z]{1,2}$"#) }
            if roomCount > teachers.count || suspect {
                let foreign = try await literal(image,japanese ? "ko-KR" : "ja-JP")
                let pattern = japanese ? #"^[가-힣]{2,5}$"# : #"^[\p{Han}ぁ-ゖァ-ヺ]{2,6}$"#
                for token in foreign {
                    guard let name=value(token.text), matches(name,pattern) else {continue}
                    let hasLabel = field(token.text) != nil ||
                        (native + second).contains { similar($0.rect,token.rect) && field($0.text) != nil }
                    guard hasLabel else {continue}
                    var corrected = token
                    corrected.text = "教师:" + name
                    if let i=index(token) {
                        guard let previous=field(items[i].text),
                              matches(previous,#"[\d*#]|^[A-Z]{1,2}$"#) else {continue}
                        items[i] = corrected
                    } else {items.append(corrected)}
                }
            }
        }
        if chinese && !japanese && items.filter({International.normalized($0.text).hasPrefix("教室:")}).count > items.filter({field($0.text) != nil}).count {
            for token in try await literal(image,"zh-Hans") where index(token)==nil {
                guard let name = field(token.text) else { continue }
                if matches(name,#"^\p{Han}{2,5}$"#),
                   let local = try await cropText(token,"zh-Hans"), field(local)==name {
                    items.append(token)
                } else if matches(name,#"^[\p{Latin} .’'-]{3,}$"#),
                          let local = try await cropText(token,"fr-FR"),
                          let spelling = value(local), fold(spelling) == fold(name) {
                    var restored = token
                    restored.text = "教师:" + (richer(spelling,name) ? spelling : name)
                    items.append(restored)
                }
            }
        }
        if latin {
            let tag = turkish ? "tr-TR" : "fr-FR"
            let base = try await literal(image,tag)
            var passes = [base]
            if turkish || matches(source,#"[çÇğĞşŞİı]"#) {
                // Small dots above capital letters can disappear on a narrow
                // agenda. Enlarge it before comparing accented variants.
                if let alternate = scaled(agenda ? 1.6 : 0.84) {
                    passes.append(try await literal(alternate,tag))
                }
            }
            for pass in passes {
                for token in pass where matches(token.text,#"\p{Latin}{2,}"#) {
                    acceptHeader(token)
                    if let i = index(token) {
                        let old = items[i].text
                        if let previous = field(old), let next=value(token.text), richer(next,previous) {
                            items[i].text = "教师:" + next
                        } else if richer(token.text,old) {
                            items[i].text=token.text
                        } else if !token.text.contains(":"), token.confidence >= 0.5,
                                  token.text.count == old.count+1,
                                  token.text.replacingOccurrences(of:#"(\p{L})\1"#,with:"$1",options:.regularExpression)==old {
                            items[i].text=token.text
                        }
                    } else if token.confidence >= 0.5 && token.rect.midX > 0.25 &&
                        matches(token.text,#"^\p{Lu}[\p{Latin} '\-]{2,}$"#) &&
                        !initial.contains(where:{$0.rect.intersects(token.rect)}) {
                        items.append(token)
                    }
                }
            }
            // Small accents can disappear at page scale, and a grid line
            // can look like one trailing letter. Require the enlarged page
            // and an independent crop at the same location to agree.
            if !turkish && matches(source, #"(?i)professeur|semaines?|lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche"#),
               let larger = scaled(1.25) {
                for token in try await literal(larger, tag) where matches(token.text, #"^\p{Lu}[\p{Latin} '-]{3,}$"#) {
                    guard let i = index(token) else { continue }
                    let current = items[i].text
                    let trailingStroke = current.count == token.text.count + 1 &&
                        current.dropLast() == token.text && current.last?.isLetter == true
                    let accent = richer(token.text, current) &&
                        token.text.compare(current, options: .diacriticInsensitive) == .orderedSame
                    guard trailingStroke || accent,
                          let local = try await cropText(items[i], tag) else { continue }
                    if local != token.text {
                        // The tiny crop can confirm the letters while losing
                        // the accent. Confirm the whole spelling at a second
                        // scale before removing a suspected extra stroke.
                        guard trailingStroke, richer(token.text, local),
                              token.text.compare(local, options: .diacriticInsensitive) == .orderedSame,
                              try await cropText(items[i], tag, scale: 1.5) == token.text else { continue }
                    }
                    if trailingStroke { items[i] = token }
                    else { items[i].text = token.text }
                }
            }
            // Mixed-language grids can have a French field label but a
            // Turkish name. Check only uncertain names, never replace a
            // base letter, and keep the original field label and geometry.
            if turkish && !agenda {
                for token in base where token.confidence < 0.8 {
                    guard let i = index(token), let old = field(items[i].text),
                          old.count >= 3, items[i].text.hasSuffix(old),
                          let seen = value(token.text), fold(seen) == fold(old),
                          let line = try await cropText(token, tag), let proposed = value(line),
                          richer(proposed, old),
                          proposed.compare(old, options: .diacriticInsensitive) == .orderedSame,
                          let enlarged = try await cropText(token, tag, scale: 1.5),
                          value(enlarged) == proposed else { continue }
                    items[i].text = String(items[i].text.dropLast(old.count)) + proposed
                }
            }
            if agenda && turkish {
                for token in base where matches(token.text,#"^(?:[IOUCGS]\p{Ll}|[A-Z]\p{Ll}+ [A-Z])"#) {
                    guard let local=try await cropText(token,tag) else {continue}
                    if day(local) != nil {
                        var label=token;label.text=local;acceptHeader(label)
                    } else if let i=index(token) {
                        let old=items[i].text
                        if richer(local,old) ||
                            (fold(local).replacingOccurrences(of:"i",with:"l") == fold(old).replacingOccurrences(of:"i",with:"l")
                             && accentCount(local)>=accentCount(old) && local.filter({$0=="i"}).count > old.filter({$0=="i"}).count) { items[i].text=local }
                    }
                }
            }
        }
        return OCRCleanup.dedupeItems(items)
    }

    // Read the header separately when the script of the labels differs from the body.
    private static func recoverHeaders(_ image:CGImage, items:[TextItem]) async -> [TextItem] {
        func day(_ s:String) -> Int? {
            let label = International.normalized(s)
            guard label.range(of:#"^(星期|周)[一二三四五六日天]$"#,options:.regularExpression) != nil else {return nil}
            return WeekdayName.detect(in:label)
        }
        let existing = items.filter { $0.rect.midY < 0.3 && day($0.text) != nil }
        guard items.filter({day($0.text) != nil}).count < 2, items.contains(where: {
            $0.text.range(of:#"\d{1,2}:\d\d"#,options:.regularExpression) != nil
        }) else { return items }
        for portion in [0.20,0.30,0.40] {
            let h = max(1,Int(Double(image.height)*portion))
            guard let crop = image.cropping(to:CGRect(x:0,y:0,width:image.width,height:h)) else { return items }
            let scale=CGFloat(h)/CGFloat(image.height)
            for tags in [["ko-KR","en-US"],["zh-Hans","en-US"],["ja-JP","en-US"],["fr-FR","es-ES","tr-TR","en-US"]] {
                guard let tokens=try? await read(crop,page:0,codesOnly:false,preference:tags,auto:false) else { continue }
                let valid=tokens.filter{day($0.text) != nil && $0.text.count>=2}
                for row in LayoutRows.group(valid) where Set(row.compactMap{day($0.text)}).count>=2 {
                    let matched=row.map{ item -> TextItem in
                        var copy=item
                        copy.rect.origin.y *= scale
                        copy.rect.size.height *= scale
                        return copy
                    }
                    guard existing.allSatisfy({ old in matched.contains{day($0.text)==day(old.text) && abs($0.rect.midX-old.rect.midX)<0.04} }) else {continue}
                    return items.filter { item in !matched.contains { $0.rect.intersects(item.rect) } } + matched
                }
            }
        }
        return items
    }

    static func recognizeStudy(_ image:CGImage) async throws -> [TextItem] {
        var items = try await recognize(image,page:0)
        // A secondary script may be entirely absent from the multilingual pass.
        // Require an isolated line and a second reading of the cropped source.
        for (tag,pattern) in [("ko-KR",#"[가-힣]{2,}"#),("ja-JP",#"[ぁ-ゖァ-ヺ]"#),("zh-Hant",#"\p{Han}{2,}"#),("en-US",#"[A-Za-z]{3,}"#)] {
            try Task.checkCancellation()
            guard let other = try? await read(image,page:0,codesOnly:false,preference:[tag],auto:false) else { continue }
            for alt in other where alt.text.range(of:pattern,options:.regularExpression) != nil &&
                !items.contains(where:{$0.rect.intersects(alt.rect)}) {
                let r=alt.rect.applying(CGAffineTransform(scaleX:CGFloat(image.width),y:CGFloat(image.height)))
                guard let crop=image.cropping(to:r.insetBy(dx:-6,dy:-6).integral),
                      let seen=try? await read(crop,page:0,codesOnly:false,preference:[tag,"en-US"],auto:false) else {continue}
                func compact(_ s:String)->String {s.filter{$0.isLetter || $0.isNumber}}
                if compact(seen.map(\.text).joined())==compact(alt.text) { items.append(alt) }
            }
        }
        return OCRCleanup.dedupeItems(items)
    }

    static func recognize(_ cgImage: CGImage, page: Int, codesOnly: Bool = false) async throws -> [TextItem] {
        let languages = ["zh-Hans","en-US","zh-Hant","ja-JP","ko-KR","fr-FR","es-ES","tr-TR"]
        var items = try await read(cgImage, page:page, codesOnly:codesOnly, preference:languages, auto:true)
        guard !codesOnly else { return items }
        func matches(_ s:String,_ pattern:String) -> Bool {
            s.range(of:pattern,options:.regularExpression) != nil
        }
        // Chinese recognition can leave gaps exactly where Japanese particles occur.
        let kana = #"[ぁ-ゖァ-ヺ]"#
        let chineseGrid = items.filter { matches($0.text,#"^(?:星期|周)[一二三四五六日天]"#) }.count >= 2
        if (chineseGrid || items.contains(where: { matches($0.text,#"^[=＝]@"#) })),
           !items.contains(where: { matches($0.text,#"[ぁ-ゖァ-ヺ가-힣À-ž]|[A-Za-z]{3,}|週|課|師|學|樓|節"#) }),
           let focused = try? await read(cgImage,page:page,codesOnly:false,preference:["zh-Hans","en-US"],auto:false),
           focused.count >= items.count * 9 / 10, !focused.isEmpty {
            return focused
        }
        let retry = items.contains { matches($0.text, kana) || $0.text.contains("曜日") ||
            matches($0.text, #"\p{Han}\s+\p{Han}.*\s+\p{Han}"#) }
        if retry, let other = try? await read(cgImage,page:page,codesOnly:false,preference:["ja-JP","en-US"],auto:false) {
            for alt in other where matches(alt.text,kana) || alt.text.contains("曜日") {
                func overlap(_ rect:CGRect)->CGFloat {let r=rect.intersection(alt.rect);return r.width*r.height}
                guard let i = items.indices.max(by:{overlap(items[$0].rect) < overlap(items[$1].rect)}),
                      items[i].rect.intersection(alt.rect).height > alt.rect.height*0.5,
                      items[i].rect.intersection(alt.rect).width > alt.rect.width*0.55 else {continue}
                let old=items[i].text
                func han(_ s:String)->String {s.replacingOccurrences(of:#"[^\p{Han}]"#,with:"",options:.regularExpression)}
                let base = han(old)
                if (alt.text.contains("曜日") && International.lookup[alt.text] != nil && International.lookup[old] == nil)
                    || (!base.isEmpty && base==han(alt.text) && !matches(old,kana)) {
                    items[i]=alt
                }
            }
        }
        // Reconcile inconsistent word breaks only within identical Hangul strings on this page.
        var spellings=[String:String]()
        var variants=items
        if items.contains(where:{ matches($0.text,#"^[가-힣]{4,}$"#) }),
           let other=try? await read(cgImage,page:page,codesOnly:false,preference:["ko-KR","en-US"],auto:false) {
            var checked = Set<String>()
            for token in items where matches(token.text,#"^[가-힣]{4,}$"#) && checked.insert(token.text).inserted {
                let r = token.rect.applying(CGAffineTransform(scaleX:CGFloat(cgImage.width),y:CGFloat(cgImage.height)))
                guard let crop=cgImage.cropping(to:r.insetBy(dx:-15,dy:-10).integral),
                      let words=try? await read(crop,page:page,codesOnly:false,preference:["ko-KR"],auto:false) else {continue}
                variants += words
            }
            variants+=other
        }
        for item in variants where matches(item.text,#"^[가-힣 ]+$"#) {
            let key=item.text.filter{!$0.isWhitespace}
            if item.text.count > (spellings[key]?.count ?? 0) {spellings[key]=item.text}
        }
        for i in items.indices {
            if let better=spellings[items[i].text.filter{!$0.isWhitespace}] {items[i].text=better}
        }
        return items
    }

    static func read(_ cgImage:CGImage,page:Int,codesOnly:Bool,preference:[String],auto:Bool,literal:Bool = false,tableMode:Bool = false) async throws -> [TextItem] {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = !codesOnly && !literal
        let supported = request.supportedRecognitionLanguages
        var selected = [Locale.Language]()
        for tag in codesOnly ? ["en-US"] : preference {
            let target = Locale.Language(identifier: tag)
            if let found = supported.first(where: { $0.languageCode == target.languageCode && $0.script == target.script }),
               !selected.contains(found) { selected.append(found) }
        }
        if !selected.isEmpty { request.recognitionLanguages = selected }
        request.automaticallyDetectsLanguage = !codesOnly && auto
        let observations = try await request.perform(on: cgImage)
        let raw: [TextItem] = observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let confidence = candidate.confidence
            // 过低置信度易产生串字，丢掉
            if !literal && !tableMode && confidence < 0.35 { return nil }
            let box = observation.boundingBox.cgRect
            // Vision 的原点在左下角，转换为左上角便于按行排序。
            let rect = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
            let text = candidate.string
                .replacingOccurrences(of: "：", with: ":")
                .folding(options:.widthInsensitive,locale:nil)
            return TextItem(text: text, rect: rect, page: page, confidence: confidence)
        }
        if tableMode {return raw}
        return OCRCleanup.dedupeItems(raw)
    }

    /// 把 OCR 结果按行排列并附上横坐标，方便大模型理解表格列（星期）与行（节次）。
    static func layoutDescription(_ items: [TextItem]) -> String {
        var lines: [String] = []
        for page in Set(items.map(\.page)).sorted() {
            let rows = LayoutRows.group(items.filter { $0.page == page })
            for row in rows {
                lines.append(row.map { "[x=\(String(format: "%.2f", $0.rect.midX)) y=\(String(format: "%.2f", $0.rect.midY))] \($0.text)" }
                    .joined(separator: "  "))
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func stripHTML(_ html: String) -> String {
        html.replacingOccurrences(of: "<br\\s*/?>|</(td|th|tr|p|div)>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }
}

#if canImport(UIKit)
extension UIImage {
    func normalizedCGImage() -> CGImage? {
        if imageOrientation == .up, let cg = cgImage { return cg }
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in draw(in: CGRect(origin: .zero, size: size)) }.cgImage
    }
}
#endif

// A ruled school timetable differs from a feed of cards. The boundaries, not
// the height of the text, say which bells a multi-period class spans.
struct SchoolRules {
  let w: Int, h: Int
  let gray: [UInt8]
  let across: [CGFloat]
  let down: [CGFloat]

  init?(_ image: CGImage) {
    let width = image.width
    let height = image.height
    guard width >= 460, height >= 260, width <= 8000, height <= 8000,
      width * height <= 24_000_000
    else { return nil }
    var data = [UInt8](repeating: 255, count: width * height)
    let ok = data.withUnsafeMutableBytes { storage -> Bool in
      guard
        let ctx = CGContext(
          data: storage.baseAddress, width: width, height: height,
          bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
          bitmapInfo: CGImageAlphaInfo.none.rawValue)
      else { return false }
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard ok else { return nil }
    w = width
    h = height
    gray = data
    func bands(_ horizontal: Bool) -> [CGFloat] {
      let size = horizontal ? height : width
      let other = horizontal ? width : height
      let offset = horizontal ? width : 1
      let pad = min(14, max(5, size / 180))
      var hits = [Int]()
      for i in pad..<(size - pad) {
        var count = 0
        for j in stride(from: 0, to: other, by: max(1, other / 400)) {
          let p = horizontal ? i * width + j : j * width + i
          let v = Int(data[p])
          if v < 205 && Int(data[p - pad * offset]) > v + 28 && Int(data[p + pad * offset]) > v + 28
          {
            count += 1
          }
        }
        if count * max(1, other / 400) * 100 >= other * (horizontal ? 23 : 18) { hits.append(i) }
      }
      var result = [CGFloat]()
      var i = 0
      while i < hits.count {
        let first = hits[i]
        while i + 1 < hits.count && hits[i + 1] - hits[i] <= max(3, size / 350) { i += 1 }
        result.append(CGFloat(first + hits[i]) / CGFloat(2 * size))
        i += 1
      }
      return result
    }
    across = bands(true)
    down = bands(false)
  }

  func hasColumnLine(_ x: CGFloat, from start: CGFloat, to end: CGFloat) -> Bool {
    let y1 = Int(start * CGFloat(h))
    let y2 = Int(end * CGFloat(h))
    guard y1 >= 0, y2 <= h, y2 > y1 else { return false }
    let mid = Int(x * CGFloat(w))
    for col in (mid - 4)...(mid + 4) where col >= 0 && col < w {
      var dark = 0
      for y in y1..<y2 where gray[y * w + col] < 170 { dark += 1 }
      if dark * 4 > (y2 - y1) * 3 { return true }
    }
    return false
  }

  func separator(_ y: CGFloat, _ l: CGFloat, _ r: CGFloat, tolerance: CGFloat) -> Bool {
    let top = max(5, Int((y - tolerance) * CGFloat(h)))
    let bottom = min(h - 6, Int((y + tolerance) * CGFloat(h)))
    let left = max(0, Int((l + (r - l) * 0.06) * CGFloat(w)))
    let right = min(w, Int((r - (r - l) * 0.06) * CGFloat(w)))
    guard top <= bottom, right > left else { return false }
    for j in top...bottom {
      var count = 0
      for x in left..<right {
        let p = j * w + x
        if gray[p] < 192 && Int(gray[p]) + 20 < max(Int(gray[p - 5 * w]), Int(gray[p + 5 * w])) {
          count += 1
        }
      }
      if count * 10 > (right - left) * 8 { return true }
    }
    return false
  }
}

extension TextExtractor {
  fileprivate struct Bell {
    var y: CGFloat
    var start, end: Int
    var period = 0
  }

  fileprivate static func schoolTable(_ image: CGImage, seed: [TextItem]) async throws
    -> ExtractedDocument?
  {
    let source = seed.map(\.text).joined(separator: "\n")
    func has(_ text: String, _ regex: String) -> Bool {
      text.range(of: regex, options: .regularExpression) != nil
    }
    guard seed.count >= 12, !has(source, #"@|＠"#),
      !seed.contains(where: { has($0.text, #"^(?:教师|教師|Teacher|教室|담당교수|担当教員):"#) })
    else { return nil }
    let tag: String
    if has(source, #"(?i)week\s*\d+\s*[-–]\s*\d+"#) && has(source, #"星期|第\d+节"#) {
      tag = "en-US"
    } else if has(source, #"(?i)pazartes[iİ]|perşembe|salı|çarşamba|sınıf|cuma"#) {
      tag = "tr-TR"
    } else if has(source, #"(?i)lunes|viernes|miércoles"#) {
      tag = "es-ES"
    } else if has(source, #"(?i)lundi|vendredi|mercredi"#) {
      tag = "fr-FR"
    } else if has(source, #"교수|시간|요일|[가-힣]{3,}"#) {
      tag = "ko-KR"
    } else if has(source, #"[ァ-ヺぁ-ゖ]|[月火水木金]\s*(?:Mon|Tue|Wed|Thu|Fri)|Japanese|[月火水木金]曜"#) {
      tag = "ja-JP"
    } else if has(source, #"星期|週[一二三四五]"#) && has(source, #"[學國語導體數節]"#) {
      tag = "zh-Hant"
    } else if has(source, #"(?i)lesson\s*\d+|monday|friday"#) {
      tag = "en-US"
    } else {
      return nil
    }
    guard let grid = SchoolRules(image), grid.down.count >= 5, grid.across.count >= 4 else {
      return nil
    }
    try Task.checkCancellation()
    let native =
      (try? await read(
        image, page: 0, codesOnly: false, preference: [tag], auto: false, tableMode: true)) ?? []
    guard native.count > 10 else { return nil }
    func day(_ s: String) -> Int? {
      for word in s.split(whereSeparator: { $0.isWhitespace || $0 == "." }) {
        let v = String(word)
        if let d = International.lookup[
          v.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
          ).replacingOccurrences(of: "ı", with: "i")]
        {
          return d
        }
        if v.hasPrefix("星期"), let c = v.last, let d = Array("一二三四五六日").firstIndex(of: c) {
          return d + 1
        }
      }
      let latin = s.split(whereSeparator: { !$0.isASCII || !$0.isLetter })
      for word in latin where word.count >= 5 {
        if let n = International.lookup[word.lowercased()] { return n }
      }
      return nil
    }
    func times(_ s: String) -> [Int] {
      let str = s as NSString
      return clockPattern.matches(in: s, range: NSRange(location: 0, length: str.length)).compactMap
      { m in
        guard let h = Int(str.substring(with: m.range(at: 1))),
          let n = Int(str.substring(with: m.range(at: 2))), h < 24, n < 60
        else { return nil }
        return 60 * h + n
      }
    }
    func inBox(_ box: CGRect) -> [TextItem] {
      native.filter { box.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }
    }
    func lines(_ items: [TextItem]) -> [String] {
      LayoutRows.group(items).map { $0.map(\.text).joined(separator: " ") }
    }
    func reread(_ box: CGRect) async throws -> [String] {
      let pixels = box.applying(
        CGAffineTransform(scaleX: CGFloat(image.width), y: CGFloat(image.height)))
      guard let crop = image.cropping(to: pixels.insetBy(dx: 3, dy: 3).integral) else { return [] }
      try Task.checkCancellation()
      let recognized =
        (try? await read(
          crop, page: 0, codesOnly: false, preference: [tag], auto: false, literal: false)) ?? []
      return lines(recognized)
    }
    var rows = [CourseDraft]()
    var skipped = false
    var retries = 0
    var teacherRects = [Int: CGRect]()
    let vertical = native.filter { $0.rect.midX < 0.25 && day($0.text) != nil }
    if vertical.count >= 4 && has(source, #"(?i)week\s*\d+"#) {
      // Day names down the side, individual bell ranges across the top.
      // Only join adjacent periods where the divider stops below the heading.
      let labels = seed.filter { $0.rect.midY < 0.23 && has($0.text, #"^第\d+节$"#) }.sorted {
        $0.rect.midX < $1.rect.midX
      }
      guard let start = labels.first, labels.count >= 4 else { return nil }
      let header = native.filter {
        $0.rect.midY > start.rect.midY && $0.rect.midY < start.rect.midY + 0.073
          && times($0.text).count >= 2
      }.sorted { $0.rect.midX < $1.rect.midX }
      let clocks = header.flatMap { times($0.text) }
      guard
        labels.enumerated().allSatisfy({ Int($0.element.text.filter(\.isNumber)) == $0.offset + 1 }
        ),
        zip(clocks, clocks.dropFirst()).allSatisfy({ $0 <= $1 })
      else { return nil }
      guard clocks.count >= labels.count * 2 else { return nil }
      var seen = Set<Int>()
      for item in vertical {
        guard let d = day(item.text), seen.insert(d).inserted,
          let top = grid.across.last(where: { $0 < item.rect.midY }),
          let bottom = grid.across.first(where: { $0 > item.rect.midY })
        else { continue }
        let cols = grid.down.filter {
          $0 > item.rect.midX && $0 < 0.99 && grid.hasColumnLine($0, from: top, to: bottom)
        }
        for (l, r) in zip(cols, cols.dropFirst()) {
          let idx = labels.indices.filter { labels[$0].rect.midX > l && labels[$0].rect.midX < r }
          guard let first = idx.first, let last = idx.last else { continue }
          let cell = CGRect(x: l, y: top, width: r - l, height: bottom - top)
          let parts = lines(inBox(cell))
          guard !parts.isEmpty else { continue }
          var courses = splitWeeks(
            parts, day: d, start: clocks[2 * first], end: clocks[2 * last + 1])
          if retries < 20
            && (courses.isEmpty
              || courses.contains(where: {
                $0.teacher.first?.isLowercase == true || $0.classroom.filter(\.isNumber).count < 3
              }))
          {
            retries += 1
            let local = try await reread(cell)
            let corrected = splitWeeks(
              local, day: d, start: clocks[2 * first], end: clocks[2 * last + 1])
            if !corrected.isEmpty && corrected.count >= courses.count { courses = corrected }
          }
          if courses.isEmpty { skipped = true }
          rows += courses
        }
      }
    } else {
      let candidates = native.filter { $0.rect.midY < 0.32 && day($0.text) != nil }
      guard let headings = LayoutRows.group(candidates).first(where: { $0.count >= 4 }),
        headings.count <= 7
      else { return nil }
      let days = headings.compactMap { day($0.text) }
      guard days.count == headings.count, Set(days).count == days.count, days == days.sorted()
      else { return nil }
      let centers = headings.map { $0.rect.midX }
      let step = (centers.last! - centers[0]) / CGFloat(centers.count - 1)
      let head = headings[0].rect.midY
      let ideal = (0...days.count).map { centers[0] + (CGFloat($0) - 0.5) * step }
      let edges = ideal.map { x -> CGFloat in
        if x > 0.982 && x < 1.018 { return 1 }
        return grid.down.min(by: { abs($0 - x) < abs($1 - x) }) ?? x
      }
      guard zip(ideal, edges).allSatisfy({ abs($0 - $1) < step * 0.19 }), edges[0] > 0.03 else {
        return nil
      }
      let side = native.filter { $0.rect.midX < edges[0] && $0.rect.midY > head }.sorted {
        $0.rect.midY < $1.rect.midY
      }
      let anchors = side.filter { !times($0.text).isEmpty }
      var bells = [Bell]()
      let french =
        tag == "fr-FR" && anchors.count >= 5
        && anchors.allSatisfy { times($0.text).count == 1 && $0.text.contains("h") }
      if french {
        for (a, b) in zip(anchors, anchors.dropFirst()) {
          bells.append(
            Bell(y: (a.rect.midY + b.rect.midY) / 2, start: times(a.text)[0], end: times(b.text)[0])
          )
        }
      } else {
        var i = 0
        while i < anchors.count {
          let item = anchors[i]
          let t = times(item.text)
          if t.count == 2 {
            bells.append(Bell(y: item.rect.midY, start: t[0], end: t[1]))
          } else if t.count == 1, i + 1 < anchors.count, times(anchors[i + 1].text).count == 1 {
            let next = anchors[i + 1]
            bells.append(
              Bell(y: (item.rect.midY + next.rect.midY) / 2, start: t[0], end: times(next.text)[0]))
            i += 1
          }
          i += 1
        }
        if bells.isEmpty {
          for token in side where has(token.text, #"(?i)^lesson\s*\d+$"#) {
            guard let n = Int(token.text.filter(\.isNumber)), n > 0, n <= 30 else { continue }
            bells.append(Bell(y: token.rect.midY, start: 0, end: 0, period: n))
          }
        }
      }
      guard bells.count >= 3, bells.count <= 32,
        bells.allSatisfy({ $0.period > 0 || ($0.end > $0.start && $0.end - $0.start <= 240) })
      else { return nil }
      var bounds = [CGFloat]()
      for i in 0...bells.count {
        let lo = i == 0 ? head : bells[i - 1].y
        let hi = i == bells.count ? min(1, lo + (lo - bells[i - 2].y) * 1.2) : bells[i].y
        let y = french ? anchors[i].rect.midY : (lo + hi) / 2
        let choices = grid.across.filter { $0 > lo && $0 < hi }
        bounds.append(choices.min(by: { abs($0 - y) < abs($1 - y) }) ?? y)
      }
      for col in days.indices {
        let l = edges[col]
        let r = edges[col + 1]
        var i = 0
        while i < bells.count {
          let first = i
          if tag == "ja-JP" || tag == "ko-KR" || french {
            while i + 1 < bells.count && bells[i + 1].start >= bells[i].end
              && bells[i + 1].start - bells[i].end <= 30
              && (!french
                || (i == first && bells[i].end - bells[i].start > 30
                  && bells[i + 1].end - bells[i + 1].start > 30
                  && inBox(
                    CGRect(x: l, y: bounds[i], width: r - l, height: bounds[i + 1] - bounds[i])
                  ).count == 1
                  && inBox(
                    CGRect(
                      x: l, y: bounds[i + 1], width: r - l, height: bounds[i + 2] - bounds[i + 1])
                  ).count == 1))
              && !grid.separator(
                bounds[i + 1], l, r, tolerance: (bells[i + 1].y - bells[i].y) * 0.28)
            { i += 1 }
          }
          let last = i
          i += 1
          var top = bounds[first]
          var bottom = bounds[last + 1]
          if bells[first].period > 0 {
            top = grid.across.last(where: { $0 < bells[first].y }) ?? top
            bottom = grid.across.first(where: { $0 > bells[last].y }) ?? bottom
          }
          let box = CGRect(x: l, y: top, width: r - l, height: bottom - top)
          let tokens = inBox(box)
          var parts = lines(tokens)
          let crossing = native.contains { t in
            t.rect.midY > top && t.rect.midY < bottom && t.rect.intersects(box)
              && t.rect.width > box.width * 1.05
          }
          if parts.isEmpty && !crossing { continue }
          if has(
            parts.joined(separator: " "),
            #"(?i)récréation|pause méridienne|午休|升旗|早讀|\(op\.|\[op\.|semestre|lecture\b"#)
          {
            skipped = true
            continue
          }
          // On a boundary-labelled axis an intermediate time may
          // cut through a partial lesson. Both outside edges of the
          // proposed span must actually exist in this weekday column.
          // A labelled break shared across columns also establishes
          // the boundary when the rule fades out over an empty cell.
          func isBreak(_ slot: Int) -> Bool {
            guard bells.indices.contains(slot) else { return false }
            return native.filter {
              $0.rect.midY > bounds[slot] && $0.rect.midY < bounds[slot + 1]
                && has($0.text, #"(?i)récréation|pause méridienne"#)
            }.count >= 2
          }
          if french
            && ((!grid.separator(top, l, r, tolerance: 0.009) && !isBreak(first - 1))
              || (!grid.separator(bottom, l, r, tolerance: 0.009) && !isBreak(last + 1)))
          {
            skipped = true
            continue
          }
          if french && first == last && tokens.allSatisfy({ $0.rect.midY > box.midY }) {
            skipped = true
            continue
          }
          if french
            && (parts.count != 2
              || abs((tokens.first?.rect.midX ?? 0) - box.midX) > box.width * 0.19)
          {
            skipped = true
            continue
          }
          if retries < 36
            && (crossing || tag == "es-ES" || tag == "ko-KR" || tag == "zh-Hant" || french
              || (tag == "tr-TR" && parts.joined().contains(where: { "ICSGUO".contains($0) })))
          {
            retries += 1
            let local = try await reread(box)
            if !local.isEmpty {
              if tag == "tr-TR" {
                func base(_ v: String) -> String {
                  v.folding(
                    options: [.diacriticInsensitive, .caseInsensitive],
                    locale: Locale(identifier: "en_US_POSIX")
                  ).filter { !$0.isWhitespace }
                }
                let a = local.joined()
                let b = parts.joined()
                if base(a) == base(b)
                  && a.decomposedStringWithCanonicalMapping.unicodeScalars.count - a.count > b
                    .decomposedStringWithCanonicalMapping.unicodeScalars.count - b.count
                {
                  parts = local
                }
              } else if crossing
                || (tag == "es-ES" && local.count == 2 && local.last!.contains("Aula"))
                || (french && local.count == 2 && local[1].hasPrefix("("))
                || (tag == "ko-KR" && local.count == parts.count)
                || (tag == "zh-Hant" && local.count == 2 && has(local[1], #"^\p{Han}{2,4}$"#)
                  && local[0].count == parts[0].count && !local[0].contains(" "))
              {
                parts = local
              }
            }
          }
          guard
            let draft = schoolCell(
              parts, tag: tag, day: days[col], first: bells[first], last: bells[last])
          else {
            skipped = true
            continue
          }
          if tag == "zh-Hant", let token = tokens.max(by: { $0.rect.midY < $1.rect.midY }) {
            teacherRects[rows.count] = token.rect
          }
          rows.append(draft)

        }
      }
    }
    guard rows.count >= 4, Set(rows.map(\.weekday)).count >= 3 else { return nil }
    // Compare OCR variants only within repeated, otherwise identical
    // cells. Never supply a missing name from another class.
    if tag == "es-ES" || tag == "zh-Hant" {
      for i in rows.indices {
        let original = rows[i].teacher
        guard !original.isEmpty else { continue }
        let names = rows.filter { $0.name == rows[i].name && $0.classroom == rows[i].classroom }
          .map(\.teacher)
        let votes = Dictionary(grouping: names, by: { $0 }).mapValues(\.count)
        guard let best = votes.max(by: { $0.value < $1.value }), best.key != original,
          best.value >= 2, best.value > (votes[original] ?? 0),
          votes.values.filter({ $0 == best.value }).count == 1
        else { continue }
        if tag == "es-ES" && best.key.filter(\.isLetter) == original.filter(\.isLetter) {
          rows[i].teacher = best.key
        } else if tag == "zh-Hant", original.count == 3, best.key.count == 3,
          original.first == best.key.first, original.last == best.key.last
        {
          // Only change a disputed spelling after verifying the same
          // name from the original pixels in this particular cell.
          rows[i].isIncluded = false
          if let rect = teacherRects[i] {
            let scaled = rect.applying(
              CGAffineTransform(scaleX: CGFloat(image.width), y: CGFloat(image.height)))
            if let crop = image.cropping(to: scaled.insetBy(dx: -12, dy: -10).integral) {
              try Task.checkCancellation()
              let result = try? await read(
                crop, page: 0, codesOnly: false, preference: [tag], auto: false, literal: true)
              if result?.map(\.text).joined().filter({ !$0.isWhitespace }) == best.key {
                rows[i].teacher = best.key
                rows[i].isIncluded = true
              }
            }
          }
        }
      }
    }
    if tag == "tr-TR" {
      for i in rows.indices {
        let original = rows[i].name
        let key = original.folding(
          options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        let alternatives = rows.map(\.name).filter {
          $0.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            == key
        }
        let votes = Dictionary(grouping: alternatives, by: { $0 }).mapValues(\.count)
        if let winner = votes.max(by: { $0.value < $1.value }),
          winner.value * 2 > alternatives.count,
          winner.value >= 2
        {
          rows[i].name = winner.key
        }
      }
    }
    if tag == "ja-JP" { reconcileLevels(&rows) }
    if tag == "ko-KR" { applyInstructorKey(seed, to: &rows) }
    return ExtractedDocument(items: seed, schoolRows: rows, schoolUnplaced: skipped)
  }

  fileprivate static let clockPattern = try! NSRegularExpression(
    pattern: #"(\d{1,2})\s*[:h]\s*(\d\d)"#)
  fileprivate static func splitWeeks(_ parts: [String], day: Int, start: Int, end: Int)
    -> [CourseDraft]
  {
    let text = parts.joined(separator: " ")
    guard start < end,
      let re = try? NSRegularExpression(
        pattern: #"(?i)\(\s*(?:optional\s+course\s*)?week[s]?\s*(\d+)\s*[-–]\s*(\d+)\s*\)"#)
    else { return [] }
    let ns = text as NSString
    let matches = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
    guard let last = matches.last else { return [] }
    let tail = ns.substring(from: NSMaxRange(last.range)).trimmingCharacters(in: .whitespaces)
    guard let roomRange = tail.range(of: #"\b[A-Z]\d?-?\d{2,5}$"#, options: .regularExpression)
    else { return [] }
    let room = String(tail[roomRange])
    let names = tail[..<roomRange.lowerBound].components(separatedBy: "/").map {
      $0.trimmingCharacters(in: .whitespaces)
    }
    guard names.count == 1 || names.count == matches.count else { return [] }
    var offset = 0
    var rows = [CourseDraft]()
    for (idx, m) in matches.enumerated() {
      let title = ns.substring(with: NSRange(location: offset, length: m.range.location - offset))
        .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
      guard !title.isEmpty, let a = Int(ns.substring(with: m.range(at: 1))),
        let b = Int(ns.substring(with: m.range(at: 2))), a > 0, b >= a, b <= 52
      else { return [] }
      let person = names.count > 1 ? names[idx] : names[0]
      rows.append(
        CourseDraft(
          name: title, classroom: room, teacher: person, weekday: day, startMinutes: start,
          endMinutes: end, weeks: Array(a...b)))
      offset = NSMaxRange(m.range)
    }
    return rows
  }
  fileprivate static func schoolCell(
    _ parts: [String], tag: String, day: Int, first: Bell, last: Bell
  ) -> CourseDraft? {
    var body = parts
    var room = ""
    var teacher = ""
    guard let tail = body.last else { return nil }
    switch tag {
    case "ko-KR":
      body = body.map {
        $0.replacingOccurrences(of: #"(?<=[가-힣])\s+\|$"#, with: " I", options: .regularExpression)
      }
      if tail.hasSuffix("호") { room = body.removeLast() }
      if let last = body.last, last.hasSuffix("교수님") {
        let name = String(body.removeLast().dropLast(3)).trimmingCharacters(in: .whitespaces)
        teacher = name.isEmpty && body.count > 1 ? body.removeLast() : name
      }
    case "ja-JP":
      if tail.range(of: #"^[A-Z]\d[\d-]*$"#, options: .regularExpression) != nil {
        room = body.removeLast()
      }
    case "zh-Hant":
      guard body.count == 2, tail.range(of: #"^\p{Han}{2,4}$"#, options: .regularExpression) != nil
      else { return nil }
      teacher = body.removeLast()
      body = body.map {
        $0.applyingTransform(StringTransform("Simplified-Traditional"), reverse: false) ?? $0
      }
    case "fr-FR":
      guard tail.hasPrefix("("), tail.hasSuffix(")") else { return nil }
      room = String(body.removeLast().dropFirst().dropLast())
    case "es-ES":
      guard body.count >= 2,
        let r = tail.range(of: #"(?i)Aula\s*\d+\w*$"#, options: .regularExpression)
      else { return nil }
      room = String(tail[r])
      teacher = String(tail[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
      body.removeLast()
    case "tr-TR":
      body = body.map { s in
        s.filter(\.isUppercase).count > 3 && s.filter(\.isLowercase).count == 1
          ? s.uppercased(with: Locale(identifier: "tr_TR")) : s
      }
    default: break
    }
    let title = body.joined(separator: " ").trimmingCharacters(in: .whitespaces)
    guard title.count >= 2, title.contains(where: { $0.isLetter }) else { return nil }
    var draft = CourseDraft(
      name: title, classroom: room, teacher: teacher, weekday: day, startPeriod: first.period,
      endPeriod: last.period, startMinutes: first.start, endMinutes: last.end)
    if first.period > 0 { draft.complete(with: SharedSettings.periodSlots) }
    return draft
  }
}

extension TextExtractor {
  fileprivate enum RowStyle { case bilingual, hanPeriods, honorific, catalog, comma, legend }

  // Interpret a day grid from its printed rules. Reject a partial header:
  // without a border on both sides of each day we cannot place its text.
  fileprivate static func ruledWeek(_ image: CGImage, seed: [TextItem]) async throws
    -> ExtractedDocument?
  {
    let text = seed.map(\.text).joined(separator: "\n")
    func has(_ s: String, _ pattern: String) -> Bool {
      s.range(of: pattern, options: .regularExpression) != nil
    }
    guard seed.count > 14, !text.contains("@"), image.width > 240, image.height > 240 else {
      return nil
    }
    let style: RowStyle
    let tag: String
    if has(text, #"(?i)classroom\s*[:：]"#), has(text, #"教室\s*[:：]"#),
      has(text, #"(?i)monday|tuesday"#)
    {
      style = .bilingual
      tag = "zh-Hans"
    } else if has(text, #"星期[一二三四五]"#), has(text, #"楼\s*\d{2,}"#),
      has(text, #"\p{Han}\s*[a-zA-Z]{3,}"#)
    {
      style = .hanPeriods
      tag = "zh-Hans"
    } else if has(text, #"(?i)\b(?:ms|mr|mrs|dr)\.\s*\p{L}"#), has(text, #"(?i)\b(?:mon|monday)\b"#)
    {
      style = .honorific
      tag = "en-US"
    } else if has(text, #"\d{1,2}\.\d\d\s*[-–—]\s*\d{1,2}\.\d\d"#),
      has(text, #"(?i)monday|pazartesi"#)
    {
      style = .catalog
      tag = "en-US"
    } else if has(text, #"\d{1,2},\d\d\s*[-–—]\s*\d{1,2},\d\d"#), has(text, #"(?i)lunes|viernes"#) {
      style = .comma
      tag = "es-ES"
    } else if has(text, #"\d{1,2}h\d\d\s*[-–—]\s*\d{1,2}h\d\d"#), has(text, #"(?i)lundi|mardi"#) {
      style = .legend
      tag = "fr-FR"
    } else {
      return nil
    }
    guard let grid = SchoolRules(image), grid.down.count >= 6, grid.across.count >= 4 else {
      return nil
    }
    try Task.checkCancellation()
    let raw =
      (try? await read(
        image, page: 0, codesOnly: false, preference: [tag], auto: false, tableMode: true)) ?? []
    let items =
      (style == .hanPeriods || style == .bilingual || style == .honorific) && !raw.isEmpty
      ? raw : seed
    func day(_ value: String) -> Int? {
      let segments = value.components(separatedBy: "/")
      for x in segments.reversed() {
        let word = x.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(
          in: CharacterSet(charactersIn: "."))
        if let n = HorizontalGridParser.explicitDayLabel(word) { return n }
        if let n = HorizontalGridParser.explicitDayLabel(International.normalized(word)) {
          return n
        }
      }
      return nil
    }
    let dayRows = LayoutRows.group(
      (style == .hanPeriods ? items : seed).filter { $0.rect.midY < 0.52 && day($0.text) != nil })
    guard let header = dayRows.first(where: { $0.count >= 4 && $0.count <= 7 }) else { return nil }
    let days = header.compactMap { day($0.text) }
    guard days == days.sorted(), Set(days).count == days.count else { return nil }
    let headY = header[0].rect.midY
    var edges = [CGFloat]()
    for h in header {
      guard let l = grid.down.last(where: { $0 < h.rect.midX }),
        let r = grid.down.first(where: { $0 > h.rect.midX }),
        r - l > 0.052, edges.isEmpty || edges.last == l
      else { return nil }
      if edges.isEmpty { edges.append(l) }
      edges.append(r)
    }
    let separator = edges[0]
    let rules = grid.across.filter { y in
      guard y > headY else { return false }
      return style != .bilingual || grid.separator(y, separator, edges.last!, tolerance: 0.003)
    }
    guard rules.count >= 3 else { return nil }
    let clock = try NSRegularExpression(pattern: #"(\d{1,2})\s*[:,.h]\s*(\d\d)"#)
    func moments(_ value: String) -> [Int] {
      let ns = value as NSString
      return clock.matches(in: value, range: NSRange(location: 0, length: ns.length)).compactMap {
        m in
        guard let h = Int(ns.substring(with: m.range(at: 1))),
          let n = Int(ns.substring(with: m.range(at: 2))), h < 24, n < 60
        else { return nil }
        return h * 60 + n
      }
    }
    func inside(_ t: TextItem, _ l: CGFloat, _ r: CGFloat, _ top: CGFloat, _ bottom: CGFloat)
      -> Bool
    {
      t.rect.midX > l && t.rect.midX < r && t.rect.midY > top && t.rect.midY < bottom
    }
    var schedule = [Int: Bell]()
    var periods = [Int: Int]()
    for i in 0..<(rules.count - 1) {
      let col = items.filter { inside($0, 0, separator, rules[i], rules[i + 1]) }
      if style == .hanPeriods {
        for v in col where v.text.count == 1 {
          if let k = Array("一二三四五六七八九十").firstIndex(of: Character(v.text)) { periods[i] = k + 1 }
        }
      } else {
        let ts = LayoutRows.group(col).flatMap { $0 }.flatMap { moments($0.text) }
        guard ts.count == 2, ts[0] < ts[1], ts[1] - ts[0] <= 240 else { continue }
        schedule[i] = Bell(y: (rules[i] + rules[i + 1]) / 2, start: ts[0], end: ts[1])
      }
    }
    if style == .hanPeriods {
      // Restore missing thin numeral strokes only if at least two printed
      // numbers agree and every intervening row has the same height.
      guard periods.count >= 2, periods.allSatisfy({ $0.value == $0.key + 1 }),
        let last = periods.keys.max(), last < rules.count - 1
      else { return nil }
      for i in 0...last {
        guard abs((rules[i + 1] - rules[i]) / (rules[1] - rules[0]) - 1) < 0.18 else { return nil }
        schedule[i] = Bell(y: (rules[i] + rules[i + 1]) / 2, start: 0, end: 0, period: i + 1)
      }
    }
    let order = schedule.keys.sorted()
    guard order.count >= 2, let last = order.last else { return nil }
    for (a, b) in zip(order, order.dropFirst()) {
      guard b == a + 1, schedule[a]!.end <= schedule[b]!.start else { return nil }
    }
    var legend = [String: Set<String>]()
    if style == .legend {
      for row in LayoutRows.group(items.filter { $0.rect.midY > rules[last + 1] })
      where row.count == 3 {
        let person = row[1].text
        guard row[0].text.contains("|"), has(person, #"^\p{L}[\p{L}. ’'-]+$"#),
          has(row[2].text, #"^\d+h"#)
        else { continue }
        for alias in row[0].text.split(separator: "|") {
          legend[String(alias).trimmingCharacters(in: .whitespaces).lowercased(), default: []]
            .insert(person)
        }
      }
    }
    var retries = 0
    func local(_ rect: CGRect, _ language: String) async throws -> [String] {
      guard retries < 32, let crop = image.cropping(to: rect.integral) else { return [] }
      retries += 1
      try Task.checkCancellation()
      let tokens =
        (try? await read(
          crop, page: 0, codesOnly: false, preference: [language], auto: false, tableMode: true))
        ?? []
      return LayoutRows.group(tokens).map { $0.map(\.text).joined(separator: " ") }
    }
    var drafts = [CourseDraft]()
    var unplaced = items.contains { item in
      item.rect.midX > separator && item.rect.midX < edges.last! && item.rect.midY > rules[last + 1]
        && item.rect.midY < rules.last! && item.text.count >= 2
        && item.text.contains(where: { $0.isLetter })
    }
    for c in days.indices {
      let l = edges[c]
      let r = edges[c + 1]
      var i = order[0]
      while i <= last {
        let start = i
        while style == .catalog && i < last && schedule[i + 1]!.start - schedule[i]!.end <= 20
          && !grid.separator(rules[i + 1], l, r, tolerance: (rules[i + 1] - rules[i]) * 0.14)
        { i += 1 }
        let end = i
        i += 1
        let top = rules[start]
        let bottom = rules[end + 1]
        let cell = items.filter { inside($0, l, r, top, bottom) }
        let crossing = items.contains { t in
          t.rect.midY > top && t.rect.midY < bottom && t.rect.minX < r && t.rect.maxX > l
            && t.rect.width > (r - l) * 1.1
        }
        guard !cell.isEmpty || crossing else { continue }
        var body = LayoutRows.group(cell).map { $0.map(\.text).joined(separator: " ") }
        let box = CGRect(x: l, y: top, width: r - l, height: bottom - top).applying(
          CGAffineTransform(scaleX: CGFloat(image.width), y: CGFloat(image.height)))
        var room = ""
        var teacher = ""
        switch style {
        case .bilingual:
          // A full-page read may fuse neighbouring titles or room labels.
          // Recover those fields inside the cell, keeping the wider
          // context for the wrapped English text when available.
          var chinese = body.first ?? ""
          let merged = !has(chinese, #"^\p{Han}"#) || has(chinese, #"[)）]\s*\p{Han}"#)
          let label = body.first(where: { $0.contains("教室") })
          var localRows = [String]()
          if merged || label?.components(separatedBy: "教室").count != 2 {
            localRows = try await local(box.insetBy(dx: 3, dy: 3), "zh-Hans")
          }
          let english = has(chinese, #"^\p{Han}"#) ? Array(body.dropFirst()) : body
          if merged { chinese = localRows.first ?? "" }
          var translation = english.filter { !$0.contains("教室") }.joined(separator: " ")
            .replacingOccurrences(
              of: #"(?i)\bclassroom\b.*$"#, with: "", options: .regularExpression
            )
            .trimmingCharacters(in: .whitespaces)
          // A missing Classroom label can leave an address after
          // the repeated level at the end of the translation.
          if let level = chinese.range(of: #"\([一二三四五六七八九十0-9]+\)$"#, options: .regularExpression),
            let end = translation.range(of: String(chinese[level])),
            has(String(translation[end.upperBound...]), #"(?i)\b(?:building|room)\b"#)
          {
            translation = String(translation[..<end.upperBound])
          }
          let location = localRows.first(where: { $0.contains("教室") }) ?? label ?? ""
          room = location.replacingOccurrences(
            of: #"^教室\s*[:：;；]\s*"#, with: "", options: .regularExpression)
          guard has(chinese, #"^\p{Han}"#), !room.isEmpty, !room.contains("教室"),
            has(translation, #"\p{Latin}"#)
          else {
            unplaced = true
            continue
          }
          body = [chinese, translation]
        case .hanPeriods:
          guard body.count == 3, has(body[2], #"\d+"#) else {
            unplaced = true
            continue
          }
          room = body.removeLast()
          teacher = body.removeLast()
        case .honorific:
          guard let name = body.last, has(name, #"(?i)^(?:Ms|Me|Ma|Mrs|Mr|Dr|Prof)\."#) else {
            unplaced = true
            continue
          }
          teacher = body.removeLast()
          if has(teacher, #"^(Me|Ma)\."#),
            let line = try await local(box.insetBy(dx: 3, dy: 3), "en-US").last,
            has(line, #"^(?:Ms|Mr|Mrs)\."#)
          {
            teacher = line
          }
        case .catalog:
          var crop = try await local(box.insetBy(dx: 3, dy: 3), "en-US")
          if body.joined().hasSuffix("1"),
            crop.joined() == String(body.joined().dropLast()).trimmingCharacters(in: .whitespaces)
          {
            let alternate = try await local(box.insetBy(dx: 10, dy: 10), "en-US")
            if alternate.joined() == crop.joined() + " I" { crop = alternate }
          }
          if crop.count >= 2
            && (crossing || body.count < 2 || body.joined().hasSuffix("1")
              || crop.joined() == body.joined() + "I")
          {
            body = crop
          }
          guard body.count >= 2, let code = body.first, has(code, #"^[A-Z]{2,8}\s*\d{2,4}"#) else {
            unplaced = true
            continue
          }
          // Standalone lowercase l at the end of a coded English
          // course is commonly the Roman level I.
          if let line = body.last, line.hasSuffix(" l"), has(line, #"\p{L}{3,} l$"#) {
            body[body.count - 1] = String(line.dropLast()) + "I"
          }
        case .legend:
          guard let title = body.first,
            !has(title, #"(?i)^(?:pause|dîner|congé|repas|récréation)$"#)
          else { continue }
          let aliases = title.split(separator: "/").map {
            String($0).trimmingCharacters(in: .whitespaces).lowercased()
          }
          let names = aliases.compactMap { legend[$0] }
          if names.count == aliases.count, let match = names.first, match.count == 1,
            names.allSatisfy({ $0 == match })
          {
            teacher = match.first!
          }
        case .comma: break
        }
        let title = body.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard title.count >= 2, title.contains(where: { $0.isLetter }) else { continue }
        let first = schedule[start]!
        let final = schedule[end]!
        var draft = CourseDraft(
          name: title, classroom: room, teacher: teacher, weekday: days[c],
          startPeriod: first.period, endPeriod: final.period, startMinutes: first.start,
          endMinutes: final.end)
        if first.period > 0 { draft.complete(with: SharedSettings.periodSlots) }
        drafts.append(draft)
      }
    }
    guard drafts.count >= 3, Set(drafts.map(\.weekday)).count >= 2 else { return nil }
    return ExtractedDocument(items: seed, schoolRows: drafts, schoolUnplaced: unplaced)
  }
}

extension TextExtractor {
  // In a translated subject grid the second line belongs to the name.
  // Keep this path separate from grids whose second line is a teacher.
  fileprivate enum SubjectLayout { case paired, numbered, splitTimes, shaded, italian }
  fileprivate static func subjectGrid(_ image: CGImage, seed: [TextItem]) async throws
    -> ExtractedDocument?
  {
    guard seed.count >= 20 else { return nil }
    func has(_ s: String, _ pattern: String) -> Bool {
      s.range(of: pattern, options: [.caseInsensitive, .regularExpression]) != nil
    }
    let signal = seed.map(\.text).joined(separator: "\n")
    guard !has(signal, #"@|(?:week|semaine)\s*\d+|第\s*\d+\s*周|(?:teacher|教师|教室|room)\s*:"#) else {
      return nil
    }
    let style: SubjectLayout
    let language: String
    if has(signal, #"Montag|Mittwoch|Donnerstag"#), has(signal, #"Monday|Wednesday|Thursday"#) {
      style = .paired
      language = "de-DE"
    } else if has(signal, #"(?:recess|assembly|school cleaning)"#), has(signal, #"[課習會級學]"#),
      has(signal, #"Mon\.|Wed\."#)
    {
      style = .numbered
      language = "zh-Hant"
    } else if has(signal, #"luned[iì]"#), has(signal, #"venerd[iì]"#) {
      style = .italian
      language = "it-IT"
    } else if has(signal, #"lunes|viernes"#), has(signal, #"recreo"#),
      !has(signal, #"\d{1,2},\d\d"#)
    {
      style = .splitTimes
      language = "es-ES"
    } else if has(signal, #"break\s*time|homeroom"#), has(signal, #"Monday|Wednesday"#),
      has(signal, #"课间|班会|午餐"#)
    {
      style = .shaded
      language = "zh-Hans"
    } else {
      return nil
    }
    guard let grid = SchoolRules(image) else { return nil }
    try Task.checkCancellation()
    let raw: [TextItem]
    let numberedPeriods = style == .numbered &&
      seed.filter { has($0.text, #"^第[一二三四五六七八九十0-9]+[節节]$"#) }.count >= 3
    if style == .italian || numberedPeriods {
      // Preserve the automatic pass for mixed Chinese and small Latin lines.
      raw = seed
    } else {
      guard let focused = try? await read(
        image, page: 0, codesOnly: false, preference: [language], auto: false, tableMode: true)
      else {
        try Task.checkCancellation()
        return nil
      }
      raw = focused
    }
    func label(_ item: TextItem) -> Int? {
      let s = item.text.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
      return HorizontalGridParser.explicitDayLabel(International.normalized(s))
    }
    func header(_ items: [TextItem]) -> [TextItem]? {
      LayoutRows.group(items.filter { $0.rect.midY < 0.3 && label($0) != nil }).first {
        $0.compactMap(label) == [1, 2, 3, 4, 5]
      }
    }
    guard let days = header(raw) ?? header(seed) else { return nil }
    let y = days[0].rect.midY
    let centers = days.map { $0.rect.midX }
    let step = (centers[4] - centers[0]) / 4
    guard step > 0.09, step < 0.2,
      centers.indices.allSatisfy({
        abs(centers[$0] - centers[0] - CGFloat($0) * step) < step * 0.17
      })
    else { return nil }
    var edges = [CGFloat]()
    for index in 0...5 {
      let target = centers[0] + (CGFloat(index) - 0.5) * step
      if style == .shaded || (style == .italian && index == 5 && target > 0.98) {
        edges.append(min(1, max(0, target)))
        continue
      }
      guard let nearest = grid.down.min(by: { abs($0 - target) < abs($1 - target) }),
        abs(nearest - target) < step * 0.21
      else { return nil }
      edges.append(nearest)
    }
    let left = edges[0]
    let clock = try NSRegularExpression(pattern: #"(?<!\d)(\d{1,2})\s*[:.]\s*(\d\d)(?!\d)"#)
    func moments(_ text: String) -> [Int] {
      let s = text as NSString
      return clock.matches(in: text, range: NSRange(location: 0, length: s.length)).compactMap {
        m in
        guard let h = Int(s.substring(with: m.range(at: 1))),
          let n = Int(s.substring(with: m.range(at: 2))), h < 24, n < 60
        else { return nil }
        return h * 60 + n
      }
    }
    func parts(_ tokens: [TextItem]) -> [String] {
      LayoutRows.group(tokens).map { $0.map(\.text).joined(separator: " ") }
    }
    var unplaced = false
    var bands = [(top: CGFloat, bottom: CGFloat, start: Int, end: Int)]()
    if style == .shaded {
      let axis = seed.filter {
        $0.rect.midX < left && $0.rect.midY > y && !moments($0.text).isEmpty
      }.sorted { $0.rect.midY < $1.rect.midY }
      var pairs = [Bell]()
      var pending: (CGFloat, Int)?
      for t in axis {
        let v = moments(t.text)
        if v.count == 2 && pending == nil {
          pairs.append(Bell(y: t.rect.midY, start: v[0], end: v[1]))
        } else if v.count == 1, let first = pending {
          pairs.append(Bell(y: (t.rect.midY + first.0) / 2, start: first.1, end: v[0]))
          pending = nil
        } else if v.count == 1 {
          pending = (t.rect.midY, v[0])
        } else {
          return nil
        }
      }
      guard pairs.count >= 4, pending == nil else { return nil }
      for i in pairs.indices {
        let p = pairs[i]
        let lower = i > 0 ? pairs[i - 1].y : y
        let upper = i + 1 < pairs.count ? pairs[i + 1].y : min(1.12, p.y + (p.y - lower))
        bands.append(((lower + p.y) / 2, min(1, (p.y + upper) / 2), p.start, p.end))
      }
    } else {
      let rules = grid.across.filter { $0 > y } + [CGFloat(1)]
      for (top, bottom) in zip(rules, rules.dropFirst()) {
        let side = raw.filter { $0.rect.midX < left && $0.rect.midY > top && $0.rect.midY < bottom }
        let times = parts(side).flatMap(moments)
        let printed = raw.filter {
          $0.rect.midX > left && $0.rect.midY > top && $0.rect.midY < bottom
        }
        if style == .splitTimes && printed.contains(where: { has($0.text, "^recreo$") }) {
          continue
        }
        if numberedPeriods {
          guard side.contains(where: { has($0.text, #"^第[一二三四五六七八九十0-9]+[節节]$"#) })
          else { continue }
        } else if style == .numbered && !side.contains(where: { has($0.text, #"^\d{1,2}\s*[^\d]*$"#) }) {
          continue
        }
        if style == .paired
          && !(1...4).contains(where: { grid.hasColumnLine(edges[$0], from: top, to: bottom) })
        {
          continue
        }
        guard times.count == 2 else {
          if !times.isEmpty && !printed.isEmpty { unplaced = true }
          continue
        }
        bands.append((top, bottom, times[0], times[1]))
      }
    }
    guard (3...25).contains(bands.count),
      bands.allSatisfy({ $0.end > $0.start && $0.end - $0.start <= 200 }),
      zip(bands, bands.dropFirst()).allSatisfy({ $0.end <= $1.start })
    else { return nil }
    // Only restore a confusable letter in an acronym when the complete
    // uppercase spelling is attested elsewhere in these same pixels.
    let capitals = Set(
      (seed + raw).flatMap { $0.text.split(whereSeparator: { !$0.isLetter }) }.map(String.init)
        .filter {
          has($0, #"^[a-z]{3,8}$"#) && $0 == $0.uppercased()
        })
    var rows = [CourseDraft]()
    for band in bands {
      let line = raw.filter {
        $0.rect.midY > band.top && $0.rect.midY < band.bottom && $0.rect.midX > left
          && $0.rect.midX < edges[5]
      }
      if line.isEmpty { continue }
      if line.count <= 2
        && line.contains(where: {
          has($0.text, #"^(?:Break\s*time|Homeroom|Lunch|Snack|Recreo)\b"#)
        })
      {
        continue
      }
      var spans = [(Int, Int)]()
      if style == .shaded {
        // No rules: a repeated, sustained change in fill is a boundary.
        // Do not expand an isolated title into empty neighbouring days.
        let boundaries = (1...4).filter {
          grid.fillChange(near: edges[$0], radius: step * 0.18, top: band.top, bottom: band.bottom)
        }
        let cuts = [0] + boundaries + [5]
        for (a, b) in zip(cuts, cuts.dropFirst()) {
          let group = line.filter { $0.rect.midX > edges[a] && $0.rect.midX < edges[b] }
          let midpoint = (edges[a] + edges[b]) / 2
          if b - a > 1 && !group.isEmpty
            && group.allSatisfy({ abs($0.rect.midX - midpoint) < step * 0.25 })
            && grid.fillChange(
              near: edges[a], radius: step * 0.18, top: band.top, bottom: band.bottom)
            && grid.hasRamp(left: edges[a], right: edges[b], top: band.top, bottom: band.bottom)
          {
            spans.append((a, b))
          } else {
            for col in a..<b { spans.append((col, col + 1)) }
          }
        }
      } else {
        spans = (0..<5).map { ($0, $0 + 1) }
      }
      for (a, b) in spans {
        let cell = line.filter { $0.rect.midX > edges[a] && $0.rect.midX < edges[b] }
        let lines = parts(cell)
        guard !lines.isEmpty else { continue }
        if style == .splitTimes && lines.count > 1
          && (lines.allSatisfy({ has($0, #"^[A-ZÁÉÍÓÚÑ]{2,5}$"#) }) || lines.contains("VSC"))
        {
          unplaced = true
          continue
        }
        var title = lines.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if style == .numbered || style == .shaded {
          title = reconcileLabel(title, capitals: capitals)
        }
        if has(title, #"放學|放学|^dismissal\b"#) { continue }
        guard title.count > 1, title.contains(where: { $0.isLetter }), moments(title).isEmpty else {
          unplaced = true
          continue
        }
        for col in a..<b {
          rows.append(
            CourseDraft(
              name: title, weekday: col + 1, startMinutes: band.start, endMinutes: band.end))
        }
      }
    }
    guard rows.count >= 5, Set(rows.map(\.weekday)).count >= 3 else { return nil }
    if numberedPeriods { reconcileTranslations(&rows) }
    if style == .splitTimes || style == .italian {
      let labels = Dictionary(grouping: raw.filter { $0.rect.midX > left }, by: \.text)
      for i in rows.indices {
        let name = rows[i].name
        let shorter = String(name.dropLast())
        guard name.range(of: #"^[A-ZÁÉÍÓÚÑ]{5,}$"#, options: .regularExpression) != nil,
          let unique = labels[name], unique.count == 1, let sample = unique.first,
          let others = labels[shorter]
        else { continue }
        if others.contains(where: { grid.sameInk(sample.rect, $0.rect) }) {
          rows[i].name = shorter
        }
      }
    }
    return ExtractedDocument(items: seed, schoolRows: rows, schoolUnplaced: unplaced)
  }

  fileprivate static func reconcileLabel(_ input: String, capitals: Set<String>) -> String {
    let tokens = input.split(separator: " ").map { word -> String in
      let s = String(word)
      guard s.range(of: #"^(?=[A-Zil]{3,8}$)[A-Z]*[il][A-Z]*$"#, options: .regularExpression) != nil
      else { return s }
      let candidate = s.replacingOccurrences(of: "l", with: "I").uppercased()
      return capitals.contains(candidate) ? candidate : s
    }
    // Scope the visual substitutions to noun phrases on bilingual grids.
    return tokens.joined(separator: " ")
      .replacingOccurrences(of: #"^本士(?=[語语](?:言|文))"#, with: "本土", options: .regularExpression)
      .replacingOccurrences(of: #"^斑(?=[級级](?:時|时|活|管))"#, with: "班", options: .regularExpression)
  }

  // Match a course key only if the same page provides an unambiguous
  // three-column legend (subject, instructor, Korean description).
  fileprivate static func applyInstructorKey(_ items: [TextItem], to rows: inout [CourseDraft]) {
    var names = [String: Set<String>]()
    let titles = Set(rows.map { $0.name.lowercased() })
    for line in LayoutRows.group(items.filter { $0.rect.midY > 0.5 }) where line.count == 3 {
      let key = line[0].text.lowercased()
      guard titles.contains(key),
        line[1].text.range(of: #"^\p{Lu}[\p{L} .'-]{1,34}$"#, options: .regularExpression) != nil,
        line[2].text.range(of: #"[가-힣]{2,}"#, options: .regularExpression) != nil
      else { continue }
      names[key, default: []].insert(line[1].text)
    }
    guard names.count >= 3 else { return }
    for i in rows.indices where rows[i].teacher.isEmpty {
      if let values = names[rows[i].name.lowercased()], values.count == 1,
        let teacher = values.first
      {
        rows[i].teacher = teacher
      }
    }
  }
}

extension SchoolRules {
  fileprivate func fillChange(near x: CGFloat, radius: CGFloat, top: CGFloat, bottom: CGFloat)
    -> Bool
  {
    let first = max(3, Int((x - radius) * CGFloat(w)))
    let last = min(w - 4, Int((x + radius) * CGFloat(w)))
    let start = max(0, Int(top * CGFloat(h)))
    let end = min(h, Int(bottom * CGFloat(h)))
    guard first <= last, end > start else { return false }
    for col in first...last {
      var hits = 0
      for y in start..<end {
        let p = y * w + col
        if gray[p + 3] > 105 && Int(gray[p - 3]) - Int(gray[p + 3]) > 33 { hits += 1 }
      }
      if hits * 2 > end - start { return true }
    }
    return false
  }
  fileprivate func hasRamp(left: CGFloat, right: CGFloat, top: CGFloat, bottom: CGFloat) -> Bool {
    let y0 = max(0, Int(top * CGFloat(h)))
    let y1 = min(h, Int(bottom * CGFloat(h)))
    guard right > left, y1 > y0 else { return false }
    let sample = [0.14, 0.4, 0.63, 0.85].map { t -> UInt8 in
      let x = max(0, min(w - 1, Int((left + (right - left) * CGFloat(t)) * CGFloat(w))))
      let col = (y0..<y1).map { gray[$0 * w + x] }.sorted()
      return col[col.count / 2]
    }
    return sample[0] > 110 && Int(sample[3]) - Int(sample[0]) > 30
      && zip(sample, sample.dropFirst()).allSatisfy { $0 < $1 }
  }
}

extension TextExtractor {
  // A list of courses has days in the body. Require a unique header, one
  // course identifier per row and agreement between translated weekdays.
  fileprivate static func courseList(_ items: [TextItem]) -> ExtractedDocument? {
    guard items.count >= 15 else { return nil }
    let fields = ["course code", "course title", "lecturer", "day and time", "room"]
    let headers = LayoutRows.group(items.filter { fields.contains($0.text.lowercased()) })
      .filter { $0.map { $0.text.lowercased() } == fields }
    guard headers.count == 1, let header = headers.first else { return nil }
    let centers = header.map { $0.rect.midX }
    guard zip(centers, centers.dropFirst()).allSatisfy({ $1 - $0 > 0.07 }) else { return nil }
    let y = header.map { $0.rect.maxY }.max()!
    let body = items.filter { $0.rect.midY > y }
    func col(_ token: TextItem) -> Int {
      let x = token.rect.midX
      return centers.indices.min { abs(centers[$0] - x) < abs(centers[$1] - x) }!
    }
    let codes = body.filter { col($0) == 0 }.sorted { $0.rect.midY < $1.rect.midY }
    guard codes.count >= 2,
      codes.allSatisfy({
        $0.text.range(of: #"^[A-Z]{2,8}[ -]?\d{2,5}[A-Z]?$"#, options: .regularExpression) != nil
      })
    else { return nil }
    let clock = try! NSRegularExpression(pattern: #"^(\d{1,2}):(\d\d)\s*[-–—]\s*(\d{1,2}):(\d\d)$"#)
    var rows = [CourseDraft]()
    for i in codes.indices {
      let cy = codes[i].rect.midY
      let top = i == 0 ? y : (cy + codes[i - 1].rect.midY) / 2
      let bottom = i + 1 == codes.count ? 1 : (cy + codes[i + 1].rect.midY) / 2
      let line = body.filter { $0.rect.midY > top && $0.rect.midY < bottom }
      func parts(_ index: Int) -> [String] {
        LayoutRows.group(line.filter { col($0) == index }).map {
          $0.map(\.text).joined(separator: " ")
        }
      }
      let slot = parts(3)
      guard slot.count == 2 else { return nil }
      let days = slot[0].split(separator: "/").map {
        HorizontalGridParser.explicitDayLabel(International.normalized(String($0)))
      }
      let t = slot[1] as NSString
      guard let day = days.first ?? nil, days.allSatisfy({ $0 == day }),
        let match = clock.firstMatch(in: slot[1], range: NSRange(location: 0, length: t.length))
      else { return nil }
      let v = (1...4).compactMap { Int(t.substring(with: match.range(at: $0))) }
      guard v.count == 4, v[0] < 24, v[2] < 24, v[1] < 60, v[3] < 60 else { return nil }
      let start = v[0] * 60 + v[1]
      let end = v[2] * 60 + v[3]
      let titles = parts(1)
      let instructors = parts(2)
      let rooms = parts(4)
      guard end > start, (1...3).contains(titles.count), instructors.count == 1,
        (1...2).contains(rooms.count)
      else { return nil }
      rows.append(
        CourseDraft(
          name: ([codes[i].text] + titles).joined(separator: " "),
          classroom: rooms.joined(separator: " "), teacher: instructors[0], weekday: day,
          startMinutes: start, endMinutes: end))
    }
    return ExtractedDocument(items: items, schoolRows: rows)
  }

  // A second numbered level on the same sheet must corroborate the Latin
  // stem and both numbers. Leave unrelated words ending in l alone.
  fileprivate static func reconcileLevels(_ rows: inout [CourseDraft]) {
    let titles = Set(rows.map(\.name))
    for i in rows.indices {
      let name = rows[i].name
      guard name.last == "l" || name.last == "I",
        let split = name.range(
          of: #"(?<=[\p{Han}ぁ-ヺ])1\s+(?=[A-Za-z])"#, options: .regularExpression)
      else { continue }
      let prefix = name[..<split.lowerBound]
      let latin = name[split.upperBound...].dropLast()
      let matches = titles.filter { other in
        guard let digit = other.last, digit.isNumber, digit != "1" else { return false }
        return other.lowercased() == "\(prefix)\(digit) \(latin)\(digit)".lowercased()
      }
      if matches.count == 1, let match = matches.first, let number = match.last {
        rows[i].name =
          String(match.dropLast()).replacingOccurrences(of: "\(number) ", with: "1 ") + "1"
      }
    }
  }

  fileprivate static func reconcileTranslations(_ rows: inout [CourseDraft]) {
    var votes = [String: [String: Int]]()
    func pair(_ name: String) -> (String, String)? {
      guard let gap = name.range(of: #"(?<=\p{Han})\s+(?=[A-Za-z])"#, options: .regularExpression)
      else { return nil }
      return (String(name[..<gap.lowerBound]), String(name[gap.upperBound...]))
    }
    for row in rows {
      if let (key, en) = pair(row.name) { votes[key, default: [:]][en, default: 0] += 1 }
    }
    for i in rows.indices {
      guard let (key, en) = pair(rows[i].name), let counts = votes[key], counts[en] == 1,
        let best = counts.max(by: { $0.value < $1.value }), best.value >= 3,
        best.value * 2 > counts.values.reduce(0, +), en.count >= 9,
        abs(best.key.count - en.count) <= 2,
        best.key.lowercased().suffix(6) == en.lowercased().suffix(6)
      else { continue }
      rows[i].name = key + " " + best.key
    }
  }
}

extension SchoolRules {
  // Compare ink profiles in the original pixels. A trailing glyph really
  // printed on the page should alter the width or the column densities.
  fileprivate func sameInk(_ a: CGRect, _ b: CGRect) -> Bool {
    func profile(_ rect: CGRect) -> [Int] {
      let x0 = max(0, Int(rect.minX * CGFloat(w)))
      let x1 = min(w, Int(ceil(rect.maxX * CGFloat(w))))
      let y0 = max(0, Int(rect.minY * CGFloat(h)))
      let y1 = min(h, Int(ceil(rect.maxY * CGFloat(h))))
      guard x0 < x1, y0 < y1 else { return [] }
      var counts = [Int](repeating: 0, count: x1 - x0)
      for y in y0..<y1 {
        for x in x0..<x1 where gray[y * w + x] < 110 { counts[x - x0] += 1 }
      }
      guard let first = counts.firstIndex(where: { $0 > 0 }),
        let last = counts.lastIndex(where: { $0 > 0 })
      else { return [] }
      return Array(counts[first...last])
    }
    let left = profile(a)
    let right = profile(b)
    guard left.count >= 28, abs(left.count - right.count) <= 2 else { return false }
    let total = left.reduce(0, +) + right.reduce(0, +)
    for offset in -2...2 {
      var shared = 0
      for i in left.indices where right.indices.contains(i + offset) {
        shared += min(left[i], right[i + offset])
      }
      if 200 * shared >= 90 * total { return true }
    }
    return false
  }
}
