import Foundation

enum DictationFidelity {
  private static let numberPattern = #"[-+−]?(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:[.:][0-9]+)*%?"#
  private static let numbers = try! NSRegularExpression(pattern: numberPattern)
  private static let chinesePercentage = try! NSRegularExpression(
    pattern: #"百分之\s*(?:[零〇一二两兩三四五六七八九十百千万萬亿億点點负負]+|[-+−]?[0-9]+(?:\.[0-9]+)?)"#)
  private static let englishPercentage: NSRegularExpression = {
    let numeral = "(?:zero|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|thousand|million|billion|trillion|point|minus|negative)"
    return try! NSRegularExpression(pattern: #"(?<![a-z0-9-])(?:"# + numeral + #"(?:[ -]+(?:and[ -]+)?"#
      + numeral + #")*|[-+−]?[0-9]+(?:\.[0-9]+)?)\s+percent\b"#)
  }()
  private static let word = try! NSRegularExpression(
    pattern: #"\p{Han}|[a-z]+(?:['’][a-z]+)*|"# + numberPattern + #"|[\p{L}\p{N}]"#)
  private static let sentenceEnd = try! NSRegularExpression(pattern: #"[。！？!?]|(?<![0-9])\.|\.(?![0-9])"#)
  private static let listNumber = try! NSRegularExpression(pattern: #"(?m)^\h*[0-9]+[.)、]\h+"#)
  private static let negative = try! NSRegularExpression(
    pattern: #"不是|不会|不要|不能|没有|不得|不用|不许|不可|别|勿|未|\b(?:no(?=\s+[a-z])|not|never|without|[a-z]+n['’]t)\b"#)
  private static let quotation = try! NSRegularExpression(pattern: #"""
    "[^"]+"|“[^”]+”|‘[^’]+’|「[^」]+」|『[^』]+』|《[^》]+》|`[^`]+`|(?<![\p{L}\p{N}])'(?:[^']|'(?=[\p{L}\p{N}]))+'(?![\p{L}\p{N}])
    """#)

  static func accept(_ edited: String, source: String, hints: String) -> String {
    guard edited != "=", edited != source else { return source }
    let quotedSource = matches(quotation, in: source)
    if !quotedSource.isEmpty && matches(quotation, in: edited) != quotedSource { return source }
    let original = source.precomposedStringWithCompatibilityMapping.lowercased()
    let draft = edited.precomposedStringWithCompatibilityMapping.lowercased()
    if original.hasSuffix("?") && !draft.hasSuffix("?") { return source }
    let range = NSRange(draft.startIndex..., in: draft)
    let content = listNumber.stringByReplacingMatches(in: draft, range: range, withTemplate: "")
    let proposed = matches(word, in: content)
    guard !proposed.isEmpty, matches(negative, in: original) == matches(negative, in: content) else {
      return source
    }
    var evidence = original
    var spellings = Set<String>()
    for hint in hints.precomposedStringWithCompatibilityMapping.lowercased().split(separator: "\n") {
      let line = String(hint)
      if line.hasPrefix("in this context the user previously corrected ") {
        let words = line.dropFirst("in this context the user previously corrected ".count)
          .components(separatedBy: " to ")
        if words.count == 2, !words[0].isEmpty, !words[1].isEmpty {
          evidence = evidence.replacingOccurrences(of: words[0], with: words[1])
        }
      } else if line.hasPrefix("preferred spelling") {
        let names = line.split(separator: ":", maxSplits: 1)
        if names.count == 2 {
          spellings.formUnion(names[1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        }
      }
    }
    if !hints.isEmpty {
      for value in Set(proposed.filter { $0.hasSuffix("%") }) {
        for spoken in matches(chinesePercentage, in: evidence) + matches(englishPercentage, in: evidence)
        where spokenPercentage(value, matches: spoken) {
          evidence = evidence.replacingOccurrences(of: spoken, with: value)
        }
      }
    }
    let tokens = matches(word, in: evidence)
    let firstEnd = sentenceEnd.firstMatch(in: evidence, range: NSRange(evidence.startIndex..., in: evidence))
    if let firstEnd, let boundary = Range(firstEnd.range, in: evidence) {
      let first = matches(word, in: String(evidence[..<boundary.lowerBound]))
      let rest = matches(word, in: String(evidence[boundary.upperBound...]))
      if first.count >= 3, !rest.isEmpty, proposed.starts(with: rest.prefix(6)),
        !proposed.starts(with: first.prefix(6)) {
        return source
      }
    }

    var index = 0
    for token in tokens {
      let next = proposed[index]
      let spelling = spellings.contains(next) && next.count >= 4 && token.count >= 4
        && next.utf8.allSatisfy { (97...122).contains($0) }
        && token.utf8.allSatisfy { (97...122).contains($0) }
        && BilingualText.distance(token, next) <= 2
      if token == next || spelling {
        index += 1
        if index == proposed.count { return edited }
      }
    }
    return source
  }

  private static func spokenPercentage(_ token: String, matches spoken: String) -> Bool {
    let value = String(token.dropLast())
    let decimal = NSDecimalNumber(string: value)
    guard decimal != .notANumber else { return false }
    let formatter = NumberFormatter()
    formatter.numberStyle = .spellOut
    let chinese = spoken.hasPrefix("百分之")
    formatter.locale = Locale(identifier: chinese ? "zh_CN" : "en_US")
    let words = formatter.string(from: decimal)?.replacingOccurrences(of: "〇", with: "零") ?? value
    if chinese {
      let compact = spoken.replacingOccurrences(of: "〇", with: "零").filter { !$0.isWhitespace }
      return compact == "百分之" + words || compact == "百分之" + value
    }
    return spoken == words + " percent" || spoken == value + " percent"
  }

  private static func matches(_ pattern: NSRegularExpression, in text: String) -> [String] {
    let string = text as NSString
    return pattern.matches(in: text, range: NSRange(location: 0, length: string.length))
      .map { string.substring(with: $0.range) }
  }
}

enum BilingualText {
  static func matches(_ pattern: String, _ text: String) -> [NSTextCheckingResult] {
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
      return []
    }
    return regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
  }
  static func distance(_ lhs: String, _ rhs: String) -> Int {
    let a = Array(lhs)
    let b = Array(rhs)
    var previous = Array(0...b.count)
    for (i, x) in a.enumerated() {
      var next = [i + 1]
      for (j, y) in b.enumerated() {
        next.append(min(next[j] + 1, previous[j + 1] + 1, previous[j] + (x == y ? 0 : 1)))
      }
      previous = next
    }
    return previous[b.count]
  }
}
