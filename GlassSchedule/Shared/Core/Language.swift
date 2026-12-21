import Foundation

enum L {
  static let languages = ["zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "es", "tr"]
  static let names = ["简体中文", "繁體中文", "English", "日本語", "한국어", "Français", "Español", "Türkçe"]
  static let key = "classioLanguage"
  static func resolve(_ selection: String, preferred: [String] = Locale.preferredLanguages)
    -> String
  {
    if languages.contains(selection) { return selection }
    for value in preferred {
      let language = Locale.Language(identifier: value)
      guard let code = language.languageCode?.identifier else { continue }
      if code == "zh" { return language.script?.identifier == "Hant" ? "zh-Hant" : "zh-Hans" }
      if languages.contains(code) { return code }
    }
    return "en"
  }

  static var current: String {
    #if os(iOS)
      if Bundle.main.bundleURL.pathExtension == "appex" {
        return resolve(
          UserDefaults(suiteName: "group.com.billieuphart.glassschedule")?.string(forKey: key) ?? ""
        )
      }
    #endif
    return resolve(UserDefaults.standard.string(forKey: key) ?? "")
  }
  private static let bundles: [String: Bundle] = {
    var result = [String: Bundle]()
    for id in languages {
      #if IMAGE_TEST
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
          .appendingPathComponent("Shared/Core/\(id).lproj")
      #else
        let url = Bundle.main.bundleURL.appendingPathComponent("\(id).lproj")
      #endif
      result[id] = Bundle(url: url)
    }
    return result
  }()
  static func t(_ key: String, _ values: Any...) -> String {
    let format = bundles[current]?.localizedString(forKey: key, value: key, table: nil) ?? key
    guard !values.isEmpty else { return format }
    // Replace only template placeholders, never braces in a course name.
    return format.components(separatedBy: "{").enumerated().map { i, part in
      guard i > 0 else { return part }
      guard let end = part.firstIndex(of: "}"), let n = Int(part[..<end]),
        values.indices.contains(n)
      else { return "{" + part }
      return String(describing: values[n]) + part[part.index(after: end)...]
    }.joined()
  }
  static func day(_ d: Int) -> String { label(d, short: false) }
  static func shortDay(_ d: Int) -> String { label(d, short: true) }
  private static func label(_ d: Int, short: Bool) -> String {
    var c = Calendar(identifier: .gregorian)
    c.locale = Locale(identifier: current)
    return (short ? c.shortWeekdaySymbols : c.weekdaySymbols)[max(0, d) % 7]
  }
}
