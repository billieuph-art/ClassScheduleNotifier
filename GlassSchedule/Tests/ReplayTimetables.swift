import AppKit
import Foundation

struct CourseFields: Codable, Equatable {
    let day, start, end: Int
    let name, person, room: String
    let weeks: [Int]
    init(_ row: CourseDraft) {
        day = row.weekday
        start = row.startMinutes
        end = row.endMinutes
        name = row.name
        person = row.teacher
        room = row.classroom
        weeks = row.weeks.sorted()
    }
}

struct Reference: Decodable {
    let ui: String
    let expected: [CourseFields]
}

struct Run: Encodable {
    let ui: String
    let expected, predicted, rejected: [CourseFields]
    let raw: [String]
    let needsWeek, unplaced: Bool
}

@main struct ReplayTimetables {
    static func main() async throws {
        let args = CommandLine.arguments
        let folder = URL(fileURLWithPath: args[1])
        let out = URL(fileURLWithPath: args[2])
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let original = UserDefaults.standard.string(forKey: L.key)
        defer { UserDefaults.standard.set(original, forKey: L.key) }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { ["png", "jpg"].contains($0.pathExtension) }.sorted { $0.lastPathComponent.split(separator: "_").reversed().joined() < $1.lastPathComponent.split(separator: "_").reversed().joined() }
        if args.count == 3 { precondition(files.count == 56) }
        var failedUI = 0, count = 0, good = 0, total = 0, hits = 0
        for file in files {
            let id = file.deletingPathExtension().lastPathComponent
            guard args.count == 3 || args.dropFirst(3).contains(id) else { continue }
            let url = folder.appendingPathComponent(id + ".json")
            let data = try Data(contentsOf: url)
            let ref = try JSONDecoder().decode(Reference.self, from: data)
            UserDefaults.standard.set(ref.ui, forKey: L.key)
            precondition(L.current == ref.ui)
            let image = NSBitmapImageRep(data: try Data(contentsOf: file))!.cgImage!
            let document = try await TextExtractor.extract(cgImage: image)
            // Share the same pixels and recognized positions across languages.
            // The extra runs exercise parsing, not eight independent OCR passes.
            if ProcessInfo.processInfo.environment["CLASSIO_ALL_UI"] == "1" {
                for ui in L.languages {
                    UserDefaults.standard.set(ui, forKey: L.key)
                    precondition(L.current == ui)
                    let preview = await ScheduleImporter.parse(document)
                    var unmatched = ref.expected
                    var exact = !preview.requiresWeekChoice && !preview.hasUnlabeledGridCells
                    for draft in preview.previewDrafts {
                        guard draft.isIncluded && draft.canCommit,
                              let i = unmatched.firstIndex(of: CourseFields(draft)) else {
                            exact = false
                            continue
                        }
                        unmatched.remove(at: i)
                    }
                    print("UI", id, ui, exact && unmatched.isEmpty ? "PASS" : "FAIL")
                    if !exact || !unmatched.isEmpty { failedUI += 1 }
                }
                UserDefaults.standard.set(ref.ui, forKey: L.key)
            }
            let parsed = await ScheduleImporter.parse(document)
            let drafts = parsed.previewDrafts
            let selected = drafts.filter { $0.isIncluded && $0.canCommit }.map(CourseFields.init)
            let other = drafts.filter { !$0.isIncluded || !$0.canCommit }.map(CourseFields.init)
            let run = Run(ui: ref.ui, expected: ref.expected, predicted: selected, rejected: other,
                          raw: document.items.map(\.text), needsWeek: parsed.requiresWeekChoice,
                          unplaced: parsed.hasUnlabeledGridCells)
            try encoder.encode(run).write(to: out.appendingPathComponent(id + ".json"))
            var left = selected
            for row in ref.expected {
                if let i = left.firstIndex(of: row) { left.remove(at: i) }
            }
            let matched = selected.count - left.count
            count += 1
            total += ref.expected.count
            hits += matched
            let ok = matched == ref.expected.count && left.isEmpty && other.isEmpty && !run.needsWeek && !run.unplaced
            if ok { good += 1 }
            print(ok ? "PASS" : "FAIL",id,matched,selected.count,other.count)
            fflush(stdout)
        }
        print("TOTAL",good,count,hits,total)
        if failedUI != 0 || count == 0 || good != count { exit(1) }
    }
}
