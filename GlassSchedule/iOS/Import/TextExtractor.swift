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
        case .unreadable: "无法读取该文件"
        case .empty: "没有识别到任何文字，请换一张更清晰的截图"
        case .emptyCalendar: "这个日历没有可导入的课程。请检查事件时间、周次规则和当前学期设置。"
        case .tooManyPDFPages: "这个 PDF 超过 24 页。请拆成每份不超过 24 页后再导入，避免漏掉后面的课程。"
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
            items = await recoverDenseText(cgImage, initial: items)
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

    private static func recoverDenseText(_ image: CGImage, initial: [TextItem]) async -> [TextItem] {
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
        }
        return OCRCleanup.dedupeItems(output)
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

    static func recognize(_ cgImage: CGImage, page: Int, codesOnly: Bool = false) async throws -> [TextItem] {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = !codesOnly
        request.recognitionLanguages = codesOnly ? [Locale.Language(identifier: "en-US")] : [Locale.Language(identifier: "zh-Hans"), Locale.Language(identifier: "en-US")]
        let observations = try await request.perform(on: cgImage)
        let raw: [TextItem] = observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let confidence = candidate.confidence
            // 过低置信度易产生串字，丢掉
            if confidence < 0.35 { return nil }
            let box = observation.boundingBox.cgRect
            // Vision 的原点在左下角，转换为左上角便于按行排序。
            let rect = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
            let text = candidate.string
                .replacingOccurrences(of: "：", with: ":")
                .applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? candidate.string
            return TextItem(text: text, rect: rect, page: page, confidence: confidence)
        }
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
