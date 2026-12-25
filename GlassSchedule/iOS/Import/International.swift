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
    let label = fold(t).replacingOccurrences(
      of: #"\.?(?:\s+\d{1,2}[/.-]\d{1,2})?$"#, with: "", options: .regularExpression)
    if let n = lookup[label] { return "周" + String(Array("一二三四五六日")[n - 1]) }
    // Only weekday headers can have a trailing calendar date.
    // Keep the range on metadata such as "Semaines 1-8".
    let clean = fold(t).replacingOccurrences(of: " ", with: "")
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

  // A timetable exported as one record per line, with explicit day and clock range.
  static func records(_ input: String, slots: [PeriodSlot]) -> [CourseDraft]? {
    let lines = input.split(whereSeparator: \.isNewline)
    var rows = [CourseDraft]()
    for line in lines {
      var parts = line.split(whereSeparator: { "|\t;,".contains($0) }).map {
        String($0).trimmingCharacters(in: .whitespaces)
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
      for field in parts.dropFirst(3) {
        let t = normalized(field)
        if t.hasPrefix("教室:") {
          draft.classroom = String(t.dropFirst(3))
        } else if t.hasPrefix("教师:") {
          draft.teacher = String(t.dropFirst(3))
        } else if t.contains("周") {
          draft.weeks = WeeksParser.parse(t)
        } else if field.range(of: #"^[A-Za-z]?-?\d{2,5}$"#, options: .regularExpression) != nil {
          draft.classroom = field
        } else {
          return nil
        }
      }
      draft.complete(with: slots, preferPeriods: false)
      guard draft.canCommit else { return nil }
      rows.append(draft)
    }
    return rows.isEmpty ? nil : rows
  }
}
