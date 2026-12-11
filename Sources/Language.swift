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
  private static let listNumber = try! NSRegularExpression(pattern: #"(?m)^\h*\d+(?:\.(?!\d)|[)、])\h*"#)
  private static let han = try! NSRegularExpression(pattern: #"\p{Han}"#)
  private static let latin = try! NSRegularExpression(pattern: #"[a-z]"#)
  private static let sequencing = try! NSRegularExpression(
    pattern: #"先.+(?:再|然后)|\bfirst\b.+\bthen\b"#)
  private static let condition = try! NSRegularExpression(
    pattern: #"只有|除非|只给|只在|必须|才可以|\b(?:only|unless|until|except|must)\b"#)
  private static let repair = try! NSRegularExpression(pattern: #"""
    (?ix) 不对|说错|口误|改成|改到|改为|更正|颠倒|反了|重新说|改计划|算了|应该是|叫错|念错
    | \b(?:i\s+mean|make\s+(?:that|it)|on\s+second\s+thought|ignore\s+that|sorry,|correction)\b
    """#)
  private static let negative = try! NSRegularExpression(
    pattern: #"不是|不会|不要|不能|没有|不得|不用|不许|不可|没|不(?!对|好意思|如|过|仅|然|错)|别|勿|未|\b(?:no(?=\s+[a-z])|not|never|without|[a-z]+n['’]t)\b"#)
  private static let quotation = try! NSRegularExpression(pattern: #"""
    "[^"]+"|“[^”]+”|‘[^’]+’|「[^」]+」|『[^』]+』|《[^》]+》|`[^`]+`|(?<![\p{L}\p{N}])'(?:[^']|'(?=[\p{L}\p{N}]))+'(?![\p{L}\p{N}])
    """#)

  static func accept(_ edited: String, source: String, hints: String) -> String {
    guard !edited.isEmpty, edited != source, !edited.hasPrefix("="), !edited.hasPrefix("```"),
      !edited.hasPrefix("{\"transcript\"") else { return source }
    let quotedSource = matches(quotation, in: source)
    if !quotedSource.isEmpty && matches(quotation, in: edited) != quotedSource { return source }
    let original = source.precomposedStringWithCompatibilityMapping.lowercased()
    let draft = edited.precomposedStringWithCompatibilityMapping.lowercased()
    if original.hasSuffix("?") && !draft.hasSuffix("?") { return source }
    if original.contains("?") && !draft.contains("?") { return source }
    guard matches(negative, in: original) == matches(negative, in: draft),
      matches(condition, in: original) == matches(condition, in: draft) else {
      return source
    }
    var evidence = withoutListNumbers(DictationList.apply(to: original))
    let candidate = withoutListNumbers(draft)
    let proposed = matches(word, in: candidate)
    guard !proposed.isEmpty else { return source }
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
    // A correction can use the noun from the first clause and a replacement modifier from a later clause.
    let tokens = matches(word, in: evidence)
    if tokens == proposed { return edited }
    guard !DictationCorrection.preservesWording(evidence) else { return source }
    // Keep both scripts when the speaker mixes languages. Evaluate after applying
    // contextual spellings so a learned transliteration is still permitted.
    if !matches(han, in: evidence).isEmpty && !matches(latin, in: evidence).isEmpty,
      matches(han, in: candidate).isEmpty || matches(latin, in: candidate).isEmpty { return source }
    let correction = !matches(repair, in: evidence).isEmpty
    let before = matches(numbers, in: evidence), after = matches(numbers, in: candidate)
    if before != after {
      // A correction can retract an earlier value, never supply an unspoken one.
      guard correction, !after.isEmpty, before.suffix(after.count).elementsEqual(after) else { return source }
    }
    if !correction && !matches(sequencing, in: evidence).isEmpty && tokens.sorted() == proposed.sorted() {
      return source
    }

    let known = Set(tokens).union(spellings)
    // A single ungrounded substitution in an otherwise identical sentence can
    // silently change a name, date or unit. Dictionary corrections are grounded.
    if tokens.count == proposed.count, !Set(proposed).isSubset(of: known),
      zip(tokens, proposed).lazy.filter({ $0 != $1 }).prefix(2).count == 1 { return source }
    let retained = proposed.filter { known.contains($0) }.count
    // Reject answers, inventions and truncated fragments. Allow fillers, local paraphrases
    // and moving existing words even when the speaker didn't use a known correction cue.
    guard retained * 5 >= proposed.count * 4,
      proposed.count <= tokens.count + max(2, tokens.count / 5),
      proposed.count >= min(2, tokens.count) else { return source }
    if !correction {
      let facts = Set(tokens).subtracting(["嗯", "呃", "啊", "uh", "um", "erm", "ah"])
      let covered = facts.intersection(proposed).count
      let replacement = !spellings.isDisjoint(with: proposed) && !spellings.isSubset(of: Set(tokens))
      guard (covered + (replacement ? 1 : 0)) * 3 >= facts.count * 2 else { return source }
    }
    return edited
  }

  private static func withoutListNumbers(_ text: String) -> String {
    let range = NSRange(text.startIndex..., in: text)
    guard listNumber.numberOfMatches(in: text, range: range) >= 2 else { return text }
    return listNumber.stringByReplacingMatches(in: text, range: range, withTemplate: "")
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
