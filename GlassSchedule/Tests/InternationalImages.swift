import AppKit
import Vision

@main struct Images {
  struct Sample {
    var tag: String, day: String, name: String, room: String, teacher: String, person: String,
      note: String
    init(_ row: String) {
      let v = row.components(separatedBy: "|")
      tag = v[0]
      day = v[1]
      name = v[2]
      room = v[3]
      teacher = v[4]
      person = v[5]
      note = v[6]
    }
  }
  static let cases = [
    "zh-Hans|星期一|建筑工程|教室|教师|李明|水在标准大气压下的沸点是100度。",
    "zh-Hant|週二|建築材料|課室|教師|陳明|光合作用將光能轉換為化學能。",
    "en|Wednesday|Data Science|Room|Teacher|David Lee|Water freezes at zero degrees Celsius.",
    "ja|木曜日|情報工学|教室|担当|山田太郎|植物は光合成で酸素を作ります。",
    "ko|금요일|컴퓨터 과학|강의실|교수|김민수|물은 섭씨 100도에서 끓는다.",
    "fr|Samedi|Géométrie|Salle|Professeur|Marie Dupont|Un triangle possède trois côtés.",
    "es|Domingo|Física aplicada|Aula|Profesor|Ana López|La velocidad es distancia dividida por tiempo.",
    "tr|Pazartesi|Bilgisayar Bilimi|Derslik|Öğretmen|Ali Kaya|Bir üçgenin üç kenarı vardır.",
  ].map(Sample.init)
  static func render(_ w: Int, _ h: Int, _ lines: [(String, Int, Int)]) -> CGImage {
    let b = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: b)!
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: w, height: h).fill()
    for (t, x, y) in lines {
      let a: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor.black,
      ]
      t.draw(
        at: NSPoint(
          x: CGFloat(x) - t.size(withAttributes: a).width / 2,
          y: CGFloat(h - y) - t.size(withAttributes: a).height / 2), withAttributes: a)
    }
    NSGraphicsContext.current = nil
    return b.cgImage!
  }
  static func clean(_ s: String) -> String {
    s.precomposedStringWithCanonicalMapping.filter { !$0.isWhitespace && !$0.isPunctuation }
  }
  static func export(_ image: CGImage, name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["CLASSIO_SAMPLE_DIR"] else { return }
    let output = URL(fileURLWithPath: folder, isDirectory: true)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    try data?.write(to: output.appendingPathComponent(name + ".png"))
  }
  static func main() async throws {
    var failures = 0
    let original = UserDefaults.standard.string(forKey: L.key)
    defer { UserDefaults.standard.set(original, forKey: L.key) }
    for (i, tag) in ["zh-CN", "zh-HK", "en-US", "ja-JP", "ko-KR", "fr-CA", "es-MX", "tr-TR"]
      .enumerated()
    {
      let expected = L.languages[i]
      precondition(L.resolve("", preferred: [tag]) == expected)
      UserDefaults.standard.set(expected, forKey: L.key)
      precondition(L.current == expected)
      let today = L.t("今天")
      print("LANG", L.current, today, L.day(1))
      if today != ["今天", "今天", "Today", "今日", "오늘", "Aujourd’hui", "Hoy", "Bugün"][i] {
        failures += 1
      }
    }
    for id in ["zh-MO", "zh-TW"] { precondition(L.resolve("", preferred: [id]) == "zh-Hant") }
    precondition(L.resolve("", preferred: ["de-DE", "fr-BE"]) == "fr")
    precondition(L.resolve("", preferred: ["de-DE"]) == "en")
    for (i, sample) in cases.enumerated() {
      let raw =
        "\(sample.day)|08:30-09:50|\(sample.name)|\(sample.teacher): \(sample.person)|\(sample.room): B203"
      let list = International.records(raw, slots: SharedSettings.periodSlots)
      guard let row = list?.first, row.name == sample.name, row.teacher == sample.person,
        row.classroom == "B203", row.weekday == i % 7 + 1, row.startMinutes == 510,
        row.endMinutes == 590
      else {
        print("TEXT FAILURE", raw)
        failures += 1
        continue
      }
    }
    let all = cases.map(\.tag)
    for i in 0..<18 {
      let s = cases[i % 8]
      let left = i == 8 ? cases[0] : (i == 9 ? cases[2] : s)
      let right = i >= 10 ? cases[(i + 3) % 8] : i == 8 ? cases[1] : (i == 9 ? cases[4] : s)
      let tag =
        i >= 10 ? left.tag + "+" + right.tag : i == 8 ? "mixedZH" : (i == 9 ? "mixedENKO" : s.tag)
      if CommandLine.arguments.count > 1 && !CommandLine.arguments.contains(tag) { continue }
      let days = [
        "星期一 星期二", "週一 週二", "Monday Tuesday", "月曜日 火曜日", "월요일 화요일", "Lundi Mardi", "Lunes Martes",
        "Pazartesi Salı", "Monday Tuesday", "月曜日 火曜日",
      ][i >= 10 ? (i + 4) % 8 : i].components(separatedBy: " ")
      var lines = [("08:00-09:40", 155, 325), ("10:00-11:40", 155, 675)]
      var expected = Set<String>()
      for (d, v) in [left, right].enumerated() {
        let x = 650 + d * 730
        lines.append((days[d], x, 85))
        for p in 0...1 {
          let y = 325 + p * 350
          let room = "A\(d+1)0\(p+1)"
          lines += [
            (v.name, x, y - 76), (v.teacher + ": " + v.person, x, y),
            (v.room + ": " + room, x, y + 76),
          ]
          expected.insert(
            "\(d+1)|\(p==0 ? 480:600)|\(p==0 ? 580:700)|\(v.name)|\(v.person)|\(room)")
        }
      }
      let grid = render(1750, 880, lines)
      UserDefaults.standard.set(i == 8 ? "en" : (i == 9 ? "ja" : all[(i + 1) % 8]), forKey: L.key)
      let doc = try await TextExtractor.extract(cgImage: grid)
      var ok = 0
      for ui in all {
        UserDefaults.standard.set(ui, forKey: "classioLanguage")
        let result = await ScheduleImporter.parse(doc)
        let rows = result.previewDrafts.filter { $0.isIncluded && $0.canCommit }.map {
          "\($0.weekday)|\($0.startMinutes)|\($0.endMinutes)|\($0.name)|\($0.teacher)|\($0.classroom)"
        }
        if Set(rows) == expected && rows.count == 4 {
          ok += 1
        } else if ui == all[0] {
          print("ERR", tag, doc.items.map(\.text), rows)
        }
      }
      let image = render(
        1560, 420, [(left.name, 780, 88), (left.note, 780, 191), (right.note, 780, 296)])
      let ocr = try await TextExtractor.recognizeStudy(image)
      let raw = LayoutRows.group(ocr).map { $0.map(\.text).joined(separator: " ") }.joined(
        separator: "\n")
      for ui in all {
        UserDefaults.standard.set(ui, forKey: L.key)
        let notes = StudyExtract.analyze(raw, course: left.name)
        if !clean(notes.summary).contains(clean(left.note))
          || !clean(notes.summary).contains(clean(right.note))
        {
          failures += 1
        }
      }
      let notes = StudyExtract.analyze(raw, course: left.name)
      let exact =
        clean(notes.title) == clean(left.name) && clean(notes.summary).contains(clean(left.note))
        && clean(notes.summary).contains(clean(right.note)) && notes.useful
        && !notes.keywords.isEmpty
      if !exact { print("NOTE", tag, raw, notes) }
      print("RESULT", tag, ok, "/8", exact)
      if !exact || ok != 8 { failures += 1 }
      fflush(stdout)
    }
    if CommandLine.arguments.count == 1 || CommandLine.arguments.contains("page") {
      let negative = [
        "速度不等于加速度。", "溫度不等於熱量。", "Mass is not weight.", "質量は重さと同じではありません。",
        "질량은 무게와 같지 않다.", "La masse n’est pas le poids.", "La masa no es el peso.",
        "Kütle ağırlık değildir.",
      ]
      for (i, s) in cases.enumerated() {
        let source = [s.name, s.note, negative[i], "v = 12.5 m/s", s.note, s.note]
        let notes = StudyExtract.analyze(source.joined(separator: "\n"), course: s.name)
        let sentences = notes.summary.components(separatedBy: .newlines)
        let complete =
          sentences.contains(negative[i]) && sentences.contains("v = 12.5 m/s")
          && sentences.contains(s.note) && Set(sentences).count == 3 && sentences.count == 3
        print("FACTS", s.tag, complete, complete ? "" : notes.summary)
        if !complete { failures += 1 }
      }
      let page = render(
        1680, 1080, cases.enumerated().map { index, s in (s.note, 840, 100 + index * 120) })
      try export(page, name: "Classio-Notes-8")
      let full = try await TextExtractor.recognizeStudy(page)
      let source = LayoutRows.group(full).map { $0.map(\.text).joined(separator: " ") }.joined(
        separator: "\n")
      let missing = cases.filter { !clean(source).contains(clean($0.note)) }
      let result = StudyExtract.analyze(source, course: "Review")
      print("PAGE", 8 - missing.count, "/8", source, "EXTRACT", result.summary, separator: "\n")
      if !missing.isEmpty
        || cases.contains(where: { !clean(result.summary).contains(clean($0.note)) })
        || result.summary.components(separatedBy: .newlines).contains(where: {
          !source.contains($0)
        })
      {
        failures += 1
      }
    }
    if CommandLine.arguments.count == 1 || CommandLine.arguments.contains("grid8") {
      var lines = [("Monday", 650, 85), ("火曜日", 1380, 85)]
      var expected = Set<String>()
      for (i, v) in cases.enumerated() {
        let row = i / 2
        let col = i % 2
        let x = 650 + col * 730
        let y = 325 + row * 350
        let h = 8 + row * 2
        let room = "B\(i+1)02"
        if col == 0 { lines.append((String(format: "%02d:00-%02d:40", h, h + 1), 155, y)) }
        lines += [
          (v.name, x, y - 76), (v.teacher + ": " + v.person, x, y),
          (v.room + ": " + room, x, y + 76),
        ]
        expected.insert("\(col+1)|\(h*60)|\(h*60+100)|\(v.name)|\(v.person)|\(room)")
      }
      let grid = render(1750, 1600, lines)
      try export(grid, name: "Classio-Grid-8")
      UserDefaults.standard.set("ja", forKey: L.key)
      let source = try await TextExtractor.extract(cgImage: grid)
      for ui in all {
        UserDefaults.standard.set(ui, forKey: L.key)
        let results = await ScheduleImporter.parse(source)
        let actual = results.previewDrafts.filter { $0.isIncluded && $0.canCommit }.map {
          "\($0.weekday)|\($0.startMinutes)|\($0.endMinutes)|\($0.name)|\($0.teacher)|\($0.classroom)"
        }
        let hits = expected.intersection(actual).count
        print("GRID8", ui, hits, "/8")
        if hits != 8 || actual.count != 8 {
          failures += 1
          if ui == all.first {
            print(
              "EXPECTED", expected.subtracting(actual), "ACTUAL", Set(actual).subtracting(expected),
              "OCR", source.items.map(\.text))
          }
        }
      }
    }
    print("FAILURES", failures)
    if failures > 0 { exit(1) }
  }
}
