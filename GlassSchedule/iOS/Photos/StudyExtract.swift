import Foundation
import NaturalLanguage

/// Extract complete source sentences instead of generating unsupported details.
enum StudyExtract {
  struct Notes {
    var title: String
    var summary: String
    var keywords: [String]
    var useful: Bool
  }

  static func analyze(_ text: String, course: String) -> Notes {
    let lines = text.split(whereSeparator: \.isNewline).map {
      String($0).trimmingCharacters(in: .whitespaces)
    }.filter { !$0.isEmpty }
    let heading = lines.first.flatMap {
      $0.count <= 64 && lines.count > 1 && !$0.contains(where: { "。.!?！？=".contains($0) })
        ? $0 : nil
    }
    let content = heading == nil ? lines : Array(lines.dropFirst())
    let excluded = Set(
      "the of is on and with this that to for des une les dans est sur del las los con son que por una para ve bir için ile 的 了 是 在 を に の が は 를 을 은 는"
        .split(separator: " ").map(String.init))
    func tokens(_ s: String) -> [String] {
      let tokenizer = NLTokenizer(unit: .word)
      tokenizer.string = s
      var words = [String]()
      tokenizer.enumerateTokens(in: s.startIndex..<s.endIndex) { range, _ in
        let word = String(s[range])
        if word.count >= 2 && word.contains(where: \.isLetter)
          && !excluded.contains(word.lowercased())
        {
          words.append(word)
        }
        return true
      }
      return words
    }
    var seen = Set<String>()
    let sentences = content.flatMap { line -> [String] in
      let splitter = NLTokenizer(unit: .sentence)
      splitter.string = line
      let parts = splitter.tokens(for: line.startIndex..<line.endIndex).map {
        String(line[$0]).trimmingCharacters(in: .whitespaces)
      }
      return parts.isEmpty ? [line] : parts
    }.filter { seen.insert($0).inserted }
    var weights = [String: Int]()
    var order = [String]()
    for word in tokens((heading ?? "") + " " + text) {
      if weights[word] == nil { order.append(word) }
      weights[word, default: 0] += 1
    }
    let ranked = order.enumerated().sorted {
      let a = weights[$0.element] ?? 0
      let b = weights[$1.element] ?? 0
      return a == b ? $0.offset < $1.offset : a > b
    }
    let keys = ranked.prefix(5).map(\.element)
    var scored = [(Int, Int)]()
    for (i, line) in sentences.enumerated() {
      var score = keys.filter { line.contains($0) }.count * 2
      if line.contains(where: \.isNumber) || line.contains("=") { score += 2 }
      if line.range(
        of: #"(?:\b(?:not|never|no|pas|jamais|değil|yok)\b|不|无|無|ない|ません|않|아니)"#,
        options: [.regularExpression, .caseInsensitive]) != nil
      {
        score += 3
      }
      if line.count >= 10 { score += 1 }
      if i == 0 { score += 2 }
      scored.append((i, score))
    }
    let byScore = scored.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
    // Retain a representative fact from each language in mixed notes.
    var languages = Set<NLLanguage>()
    var best = [Int]()
    let supported: Set<NLLanguage> = [
      .simplifiedChinese, .traditionalChinese, .japanese, .korean, .english, .french, .spanish,
      .turkish,
    ]
    for (index, _) in byScore.prefix(40) {
      let line = sentences[index]
      if line.count >= 8, let language = NLLanguageRecognizer.dominantLanguage(for: line),
        supported.contains(language), languages.insert(language).inserted
      {
        best.append(index)
      }
    }
    for (index, _) in byScore where best.count < 3 && !best.contains(index) { best.append(index) }
    best.sort()
    let excerpts = best.map { sentences[$0] }.joined(separator: "\n")
    let letters = text.filter(\.isLetter).count
    let usable = (letters >= 6 || (letters >= 2 && text.contains("="))) && !sentences.isEmpty
    return Notes(
      title: heading ?? (keys.first ?? course), summary: excerpts, keywords: keys, useful: usable)
  }
}
