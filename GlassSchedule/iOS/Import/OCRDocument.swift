import Foundation
import CoreGraphics

/// OCR 得到的一段文字及其在页面中的位置（归一化坐标，原点在左上角）。
struct TextItem: Hashable {
    var text: String
    var rect: CGRect
    var page: Int
    /// Vision 候选置信度 0…1；旧路径或无置信度时为 1。
    var confidence: Float = 1
}

struct PrintedCourseCard {
    var rect: CGRect
    var lines: [String]
}

struct ExtractedDocument {
    var items: [TextItem] = []
    var plainText: String = ""
    var icsCourses: [CourseDraft] = []
    var printedCards: [PrintedCourseCard] = []
    var snapshotWeek: Int? = nil
    var schoolRows: [CourseDraft]? = nil
    var schoolUnplaced = false
}

enum LayoutRows {
    static func group(_ items: [TextItem]) -> [[TextItem]] {
        let sorted = items.sorted { $0.rect.midY < $1.rect.midY }
        var rows: [[TextItem]] = []
        for item in sorted {
            if let last = rows.last?.last, abs(last.rect.midY - item.rect.midY) < max(0.006, item.rect.height * 0.5) {
                rows[rows.count - 1].append(item)
            } else {
                rows.append([item])
            }
        }
        return rows.map { $0.sorted { $0.rect.minX < $1.rect.minX } }
    }
}
