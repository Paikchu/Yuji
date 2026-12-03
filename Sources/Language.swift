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
    if !hints.isEmpty {
      // A spelling or tone preference does not supply new measurements. Accept numeric
      // identifiers in the glossary and equivalent spoken percentages such as 百分之十五.
      let supplied = Set(matches(numbers, in: original) + matches(numbers, in: hints))
      let added = Set(matches(numbers, in: content)).subtracting(supplied)
      return added.allSatisfy { spokenPercentage($0, occursIn: original) } ? edited : source
    }
    // Plain dictation permits punctuation changes and deletions. New words, values or reordered
    // facts need evidence beyond a text-only model, so retain the original in those cases.
    var index = 0
    for token in matches(word, in: original) where token == proposed[index] {
      index += 1
      if index == proposed.count { return edited }
    }
    return source
  }

  private static func spokenPercentage(_ token: String, occursIn original: String) -> Bool {
    guard token.last == "%" else { return false }
    let value = String(token.dropLast())
    let decimal = NSDecimalNumber(string: value)
    guard decimal != .notANumber else { return false }
    let formatter = NumberFormatter()
    formatter.numberStyle = .spellOut
    formatter.locale = Locale(identifier: "zh_CN")
    let chinese = formatter.string(from: decimal)?.replacingOccurrences(of: "〇", with: "零") ?? value
    formatter.locale = Locale(identifier: "en_US")
    let english = formatter.string(from: decimal) ?? value
    let zh = matches(chinesePercentage, in: original).map {
      $0.replacingOccurrences(of: "〇", with: "零").filter { !$0.isWhitespace }
    }
    let en = matches(englishPercentage, in: original)
    return zh.contains("百分之" + chinese) || zh.contains("百分之" + value)
      || en.contains(english + " percent") || en.contains(value + " percent")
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
