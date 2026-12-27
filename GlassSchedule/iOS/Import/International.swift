import Foundation

enum International {
  static let days = [
    "monday lunedì mon lundi lun lunes pazartesi pzt 月曜日 月曜 월요일 월 週一",
    "tuesday martedì tue tues mardi mar martes salı sal 火曜日 火曜 화요일 화 週二",
    "wednesday mercoledì wed mercredi mer miércoles mié miercoles miércoles çarşamba çar 水曜日 水曜 수요일 수 週三",
    "thursday giovedì thu thurs jeudi jeu jueves jue perşembe per 木曜日 木曜 목요일 목 週四",
    "friday venerdì fri vendredi ven viernes vie cuma cum 金曜日 金曜 금요일 금 週五",
    "saturday sabato sat samedi sam sábado sáb cumartesi cmt 土曜日 土曜 토요일 토 週六",
    "sunday domenica sun dimanche dim domingo dom pazar paz 日曜日 日曜 일요일 일 週日 週天",
  ]
  private static func fold(_ s: String) -> String {
    s.folding(
      options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
      locale: Locale(identifier: "en_US_POSIX")
    ).replacingOccurrences(of: "ı", with: "i")
  }
  static let lookup: [String: Int] = {
    var result = [String: Int]()
    for (i, row) in days.enumerated() {
      for word in row.split(separator: " ") { result[fold(String(word))] = i + 1 }
    }
    return result
  }()
  static func normalized(_ value: String) -> String {
    let t = value.trimmingCharacters(in: .whitespacesAndNewlines)
    let folded = fold(t)
    let label = folded.replacingOccurrences(
      of: #"\.?(?:\s+\d{1,2}[/.-]\d{1,2})?$"#, with: "", options: .regularExpression)
    if let n = lookup[label] { return "周" + String(Array("一二三四五六日")[n - 1]) }
    // Only weekday headers can have a trailing calendar date.
    // Keep the range on metadata such as "Semaines 1-8".
    // Preserve list separators before joining a multi-word label. Removing
    // all spaces first would turn "Weeks 1 3" into a single week 13.
    let spaced = folded.contains(where: \.isNumber) && folded.contains(where: \.isWhitespace)
      ? folded.replacingOccurrences(of: #"([0-9](?:[周週]|주차?)?)\s+(?=[第제]?[0-9])"#,
                                    with: "$1,", options: .regularExpression)
      : folded
    let clean = spaced.filter { !$0.isWhitespace }
    if [
      "oddweeks", "oddweek", "semainesimpaires", "semanasimpares", "tekhaftalar", "奇数週", "홀수주",
      "單週", "單周",
    ].contains(clean) {
      return "单周"
    }
    if [
      "evenweeks", "evenweek", "semainespaires", "semanaspares", "cifthaftalar", "偶数週", "짝수주", "雙週",
      "雙周",
    ].contains(clean) {
      return "双周"
    }
    if ["weekly", "everyweek", "chaquesemaine", "cadasemana", "herhafta", "毎週", "每週", "매주"]
      .contains(clean)
    {
      return "每周"
    }
    if clean.range(
      of:
        #"^(?:week|semaine|semana|hafta|第)?\d{1,2}(?:週目|주차|\.hafta)$|^(?:week|semaine|semana|hafta)\d{1,2}$"#,
      options: .regularExpression) != nil
    {
      return "第" + clean.filter(\.isNumber) + "周"
    }
    if clean.range(
      of:
        #"^(?:(?:periods?|periode|cours|hora|clase|ders)\d{1,2}(?:[-–]\d{1,2})?|\d{1,2}(?:[-–]\d{1,2})?(?:限目?|時限|교시|\.ders|節))$"#,
      options: .regularExpression) != nil
    {
      return "第" + clean.filter { $0.isNumber || "-–".contains($0) } + "节"
    }
    if clean.range(
      of: #"^(?:weeks?|semaines?|semanas?|haftalar)?\d{1,2}[-–]\d{1,2}(?:週|주차|hafta)?$"#,
      options: .regularExpression) != nil && clean.contains(where: { $0.isLetter })
    {
      return clean.filter { $0.isNumber || "-–".contains($0) } + "周"
    }
    if let weeks = weekField(clean) { return weeks }
    for (key, pattern) in [
      (
        "教师:",
        #"^(?:teacher|lecturer|instructor|professor|professeur|enseignant[e]?|profesor[a]?|prof\.?|docente|öğretmen|öğretim üyesi|担当教員|担当|教員|先生|교수님?|담당교수|강사|교사|教師|老師|講師|授課老師|教授)(?:\s*[:：]\s*|\s+)"#
      ),
      (
        "教室:",
        #"^(?:room|classroom|location|salle|aula|salón|salon|derslik|sınıf|강의실|교실|장소|課室|地點|場所|教室)(?:\s*[:：]\s*|\s+)"#
      ),
    ] {
      if let prefix = t.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
        return key + String(t[prefix.upperBound...])
      }
    }
    return t
  }

  /// Only translate complete week fields, never bare room numbers or words inside a title.
  private static func weekField(_ text: String) -> String? {
    guard text.contains(where: \.isNumber), text.contains(where: \.isLetter),
          text.count <= 160 else { return nil }
    var value = text
    if value.contains("hafta") {
      // Turkish ordinal dots belong to the endpoints, not to a decimal.
      value = value.replacingOccurrences(of: #"(?<=\d)\.(?=[–—~\-]|hafta)"#,
                                         with: "", options: .regularExpression)
    }
    let tokens = [
      (#"weeks?|semaines?|semanas?|haftalar|hafta|주차|주|周次"#, "周"),
      (#"제(?=[0-9])"#, "第"),
      (#"odd|impaires?|impares?|tek|奇数|홀수"#, "单"),
      (#"even|paires?|pares?|cift|偶数|짝수"#, "双")
    ]
    for (pattern, replacement) in tokens {
      value = value.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
    }
    value = WeeksParser.normalized(value)
    guard value.contains("周") else { return nil }
    // Only a complete, labelled week field may use words as range separators.
    value = value.replacingOccurrences(of: #"(?<=\d)(?:to|au?)(?=\d)"#, with: "-", options: .regularExpression)
    value = value.replacingOccurrences(of: #"^(?:([单双])周|周([单双])?):?([0-9][0-9,、-]*)$"#,
                                       with: "$3周$1$2", options: .regularExpression)
      .replacingOccurrences(of: #"^周:?(?=\d)"#, with: "", options: .regularExpression)
    guard value.range(of: #"^第?[0-9][0-9,、;()每周单双第-]*$"#, options: .regularExpression) != nil
    else { return nil }
    if value.contains("周") { return value }
    if let tag = value.firstIndex(where: { "每单双(".contains($0) }) { value.insert("周", at: tag) }
    else { value += "周" }
    return value
  }

  // Use one column separator per row. Commas inside a tabular week field,
  // a quoted CSV cell or a quoted course name belong to that cell.
  private static func columns(_ line: Substring) -> [String]? {
    let separator = line.first { "\t|;,".contains($0) }
    guard let separator else { return [String(line).trimmingCharacters(in: .whitespaces)] }
    var fields: [String] = []
    var field = ""
    var quoted = false
    var index = line.startIndex
    while index < line.endIndex {
      let ch = line[index]
      index = line.index(after: index)
      if ch == "\"" && (quoted || field.trimmingCharacters(in: .whitespaces).isEmpty) {
        if quoted && index < line.endIndex && line[index] == "\"" {
          field.append(ch)
          index = line.index(after: index)
        } else {
          quoted.toggle()
        }
      } else if ch == separator && !quoted {
        fields.append(field.trimmingCharacters(in: .whitespaces))
        field = ""
      } else {
        field.append(ch)
      }
    }
    guard !quoted else { return nil }
    fields.append(field.trimmingCharacters(in: .whitespaces))
    // Some exports omit CSV quotes around the last, explicitly labelled
    // week list. Never consume a preceding room, course or teacher column.
    if separator == ",", fields.count >= 5 {
      var start = fields.count
      for i in (3..<fields.count).reversed() {
        let part = fold(fields[i]).filter { !$0.isWhitespace }
        guard part.range(of: #"^(?:weeks?|semaines?|semanas?|haftalar|第)?[0-9]{1,2}(?:[-–][0-9]{1,2})?(?:[周週]|주차)?$"#,
                         options: .regularExpression) != nil else { break }
        start = i
        if part.first?.isLetter == true { break }
      }
      if start < fields.count - 1 {
        let list = fields[start...].joined(separator: ",")
        if list.contains(where: \.isLetter), normalized(list).contains("周") {
          fields.replaceSubrange(start..., with: [list])
        }
      }
    }
    return fields
  }
  static func document(_ source: ExtractedDocument) -> ExtractedDocument {
    var output = source
    output.items = source.items.map { item in
      var token = item
      token.text = normalized(item.text)
      return token
    }
    output.printedCards = source.printedCards.map {
      PrintedCourseCard(rect: $0.rect, lines: $0.lines.map(normalized))
    }
    return output
  }
  // A plain-text row can also use spaces, but only trust a complete weekday,
  // a clock range and an explicit room label. Keep spaces within the title.
  private static func spacedRecord(_ text: String) -> [String]? {
    let fields = text.split(whereSeparator: \.isWhitespace)
    guard fields.count >= 5,
          normalized(String(fields[0])).range(of: #"^(?:星期|周)[一二三四五六日天]$"#,
                                             options: .regularExpression) != nil,
          fields[1].range(of: #"^[0-9]{1,2}[:：][0-9]{2}[-–—~][0-9]{1,2}[:：][0-9]{2}$"#,
                          options: .regularExpression) != nil else { return nil }
    let room = normalized(fields.suffix(2).joined(separator: " "))
    guard room.range(of: #"^教室:[A-Za-z]{0,3}-?[0-9]{1,5}[A-Za-z]?$"#,
                     options: .regularExpression) != nil else { return nil }
    let title = fields.dropFirst(2).dropLast(2).joined(separator: " ")
    // Avoid consuming another time range or a second labeled field as title text.
    guard !title.contains(":"), !title.contains("：") else { return nil }
    return [String(fields[0]), String(fields[1]), title, room]
  }

  static func weekSelection(_ text: String) -> (weeks: [Int], range: ClosedRange<Int>?)? {
    // Parse hand-entered numbers before removing any spaces for a translation.
    if let exact = WeeksParser.customSelection(text) { return exact }
    let label = normalized(text)
    return label == text ? nil : WeeksParser.customSelection(label)
  }

  // A timetable exported as one record per line, with explicit day and clock range.
  static func records(_ input: String, slots: [PeriodSlot]) -> [CourseDraft]? {
    let lines = input.split(whereSeparator: \.isNewline)
    var rows = [CourseDraft]()
    for (index, line) in lines.enumerated() {
      guard var parts = columns(line) else { return nil }
      if index == 0, lines.count > 1 {
        if parts.count == 1 && parts[0].range(of: #"(?:[课課][程]?表|timetable|schedule)$"#,
                                                 options: [.regularExpression, .caseInsensitive]) != nil { continue }
        if parts.count >= 3 && ["day","weekday","星期","曜日","요일","jour","dia","gun"].contains(fold(parts[0])) &&
           ["time","时间","時間","시각","시간","heure","hora","saat"].contains(fold(parts[1])) { continue }
      }
      if parts.count == 1, let fields = spacedRecord(parts[0]) { parts = fields }
      guard parts.count >= 3, let day = WeekdayName.detect(in: normalized(parts[0])),
        !parts[2].isEmpty
      else { return nil }
      let times = parts[1].split(whereSeparator: { "-–—~".contains($0) }).map { String($0) }
      guard times.count == 2, let start = TimeFormat.minutes(from: times[0]),
        let end = TimeFormat.minutes(from: times[1]), start < end
      else { return nil }
      var draft = CourseDraft(name: parts[2], weekday: day, startMinutes: start, endMinutes: end)
      var weekFields: [String] = []
      for field in parts.dropFirst(3) where !field.isEmpty {
        let t = normalized(field)
        if t.hasPrefix("教室:") {
          draft.classroom = String(t.dropFirst(3))
        } else if t.hasPrefix("教师:") {
          draft.teacher = String(t.dropFirst(3))
        } else if t.contains("周") || t.range(of: #"^\d{1,2}(?:[-,、]\d{1,2})+(?:\(?[单双]\)?)?$"#,
                                              options: .regularExpression) != nil {
          weekFields.append(t)
        } else if field.range(of: #"^[A-Za-z]?-?\d{2,5}$"#, options: .regularExpression) != nil {
          draft.classroom = field
        } else {
          return nil
        }
      }
      draft.complete(with: slots, preferPeriods: false)
      guard draft.canCommit else { return nil }
      if !weekFields.isEmpty {
        let input = weekFields.joined(separator: ",")
        if let selection = WeeksParser.customSelection(input) {
          draft.weeks = selection.weeks
          draft.weekRange = selection.range
        } else {
          // An unrecognised range must be reviewed, not silently extended to every week.
          draft.invalidWeekInput = input
        }
      }
      rows.append(draft)
    }
    return rows.isEmpty ? nil : rows
  }
}
