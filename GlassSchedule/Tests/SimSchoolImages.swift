import UIKit
import SwiftData
import Foundation

@main struct SchoolImages {
  @MainActor static func main() async throws {
    let argv = CommandLine.arguments
    let directory = URL(fileURLWithPath: argv[1])
    let dest = URL(fileURLWithPath: argv[2])
    try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
    let files = try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: nil)
    let saved = UserDefaults.standard.string(forKey: L.key)
    defer { UserDefaults.standard.set(saved, forKey: L.key) }
    let language = ProcessInfo.processInfo.environment["CLASSIO_TEST_LANGUAGE"] ?? "en"
    guard L.languages.contains(language) else { fatalError("Invalid test language") }
    UserDefaults.standard.set(language, forKey: L.key)
    precondition(L.current == language)
    print("App language", L.current)
    for url in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
    where url.pathExtension == "png" {
      let id = url.deletingPathExtension().lastPathComponent
      if argv.count > 3 && !argv.dropFirst(3).contains(id) { continue }
      let image = UIImage(data: try Data(contentsOf: url))!
      do {
        let document = try await TextExtractor.extract(image: image)
        let result = await ScheduleImporter.parse(document)
        let rows: [[String: Any]] = result.previewDrafts.map { d in
          [
            "day": d.weekday, "s": d.startMinutes, "e": d.endMinutes, "first": d.startPeriod,
            "last": d.endPeriod, "title": d.name, "teacher": d.teacher, "room": d.classroom,
            "weeks": d.weeks, "valid": d.canCommit, "selected": d.isIncluded && d.canCommit,
          ]
        }
        let boxes: [[Any]] = document.items.map {
          [
            $0.text, Double($0.rect.midX), Double($0.rect.midY), Double($0.rect.width),
            Double($0.rect.height), Double($0.confidence),
          ]
        }
        let container = try ModelContainer(for: Course.self, StudyMaterial.self,
             configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let writer = ModelContext(container)
        var confirmed = result.previewDrafts
        for idx in confirmed.indices {confirmed[idx].isIncluded = true}
        try CourseImportStore.save(confirmed, major: "", replacing: true, in: writer)
        try CourseImportStore.save(confirmed, major: "", replacing: false, in: writer)
        let reader = ModelContext(container)
        let saved = try reader.fetch(FetchDescriptor<Course>())
        let persisted: [[String:Any]] = saved.map { d in
          ["day":d.weekday,"s":d.startMinutes,"e":d.endMinutes,"first":d.startPeriod,"last":d.endPeriod,
           "title":d.name,"teacher":d.teacher,"room":d.classroom,"weeks":d.weeks,"selected":true]
        }
        let report: [String: Any] = [
          "saved":persisted, "language":L.current,
          "items": boxes, "rows": rows, "unplaced": result.hasUnlabeledGridCells,
          "needsWeek": result.requiresWeekChoice,
        ]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
          .write(to: dest.appendingPathComponent(id + ".json"))
        print(
          id, rows.count, "preview", rows.filter { $0["selected"] as? Bool == true }.count,
          "selected")
      } catch {
        print(id, error)
        try JSONSerialization.data(withJSONObject: [
          "rows": [], "items": [], "error": String(describing: error),
        ]).write(to: dest.appendingPathComponent(id + ".json"))
      }
      fflush(stdout)
    }
  }
}
