import Foundation
import PDFKit
import UIKit
import UniformTypeIdentifiers
import Vision

enum ImportError: LocalizedError {
    case unreadable
    case empty

    var errorDescription: String? {
        switch self {
        case .unreadable: "无法读取该文件"
        case .empty: "没有识别到任何文字，请换一张更清晰的截图"
        }
    }
}

enum TextExtractor {
    static let supportedTypes: [UTType] = [
        .pdf, .image, .png, .jpeg, .heic, .plainText, .commaSeparatedText, .html,
        UTType(filenameExtension: "ics") ?? .calendarEvent,
    ]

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
            return ExtractedDocument(plainText: text, icsCourses: ICSParser.parse(text))
        }
        if type.conforms(to: .html) {
            return ExtractedDocument(plainText: stripHTML(text))
        }
        return ExtractedDocument(plainText: text)
    }

    static func extract(image: UIImage) async throws -> ExtractedDocument {
        guard let cgImage = image.normalizedCGImage() else { throw ImportError.unreadable }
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
            || (teacherLabels >= 8 && roomLabels < teacherLabels) {
            items = await recoverDenseText(cgImage, initial: items)
        }
        guard !items.isEmpty else { throw ImportError.empty }
        return ExtractedDocument(items: items, plainText: "")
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

    /// PDF 同时读取文字层，并把每页渲染成图片做 OCR 以保留表格布局（扫描版 PDF 也能识别）。
    private static func extractPDF(_ url: URL) async throws -> ExtractedDocument {
        guard let pdf = PDFDocument(url: url) else { throw ImportError.unreadable }
        var document = ExtractedDocument()
        var texts: [String] = []
        for index in 0..<min(pdf.pageCount, 6) {
            guard let page = pdf.page(at: index) else { continue }
            if let text = page.string, !text.isEmpty { texts.append(text) }
            let bounds = page.bounds(for: .mediaBox)
            let scale = max(1, 2400 / max(bounds.width, bounds.height))
            let image = page.thumbnail(of: CGSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox)
            if let cg = image.cgImage {
                document.items += try await recognize(cg, page: index)
            }
        }
        document.plainText = texts.joined(separator: "\n")
        if document.items.isEmpty && document.plainText.isEmpty { throw ImportError.empty }
        return document
    }

    static func recognize(_ cgImage: CGImage, page: Int) async throws -> [TextItem] {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = [Locale.Language(identifier: "zh-Hans"), Locale.Language(identifier: "en-US")]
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

extension UIImage {
    func normalizedCGImage() -> CGImage? {
        if imageOrientation == .up, let cg = cgImage { return cg }
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in draw(in: CGRect(origin: .zero, size: size)) }.cgImage
    }
}
