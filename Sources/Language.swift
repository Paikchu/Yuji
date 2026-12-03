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
  private static let filler: Set<String> = ["呃", "嗯", "uh", "um", "erm", "ah"]
  // Wider, structured corrections are resolved by DictationCorrection before proofreading.
  private static let repair = try! NSRegularExpression(pattern: #"""
    (?ix) [啊呃嗯]?[.,，。]\s*
    (?: (?:不对|(?:我)?说错了)[,，]?\s*(?:改到|改成|改为|换到|应该是|是)?
      | (?:(?:no|sorry)[,.]?\s*)?(?:make\s+that|i\s+mean)\b | (?:no|sorry)(?=,) )
    """#)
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
    let proposed = matches(word, in: draft)
    guard !proposed.isEmpty, matches(negative, in: original) == matches(negative, in: draft) else {
      return source
    }
    var evidence = DictationList.apply(to: original)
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
    let text = evidence as NSString
    let range = NSRange(location: 0, length: text.length)
    let words = word.matches(in: evidence, range: range)
    let tokens = words.map { text.substring(with: $0.range) }
    let literal = DictationCorrection.preservesWording(evidence)
    let repairs: [NSRange] = literal ? [] : repair.matches(in: evidence, range: range).map { marker in
      var slot = marker.range
      let prefix = NSRange(location: 0, length: slot.location)
      text.enumerateSubstrings(in: prefix, options: [.byWords, .reverse, .substringNotRequired]) {
        _, word, _, stop in
        slot = NSUnionRange(word, marker.range)
        stop.pointee = true
      }
      return slot
    }

    func canOmit(_ gap: Range<Int>, at next: Int) -> Bool {
      guard !gap.isEmpty else { return true }
      let dropped = tokens[gap].filter { !filler.contains($0) }
      if dropped.isEmpty { return true }
      guard !literal else { return false }
      if proposed[..<next].suffix(dropped.count).elementsEqual(dropped)
        || proposed[next...].starts(with: dropped) { return true }
      guard next < proposed.count else { return false }
      let start = words[gap.lowerBound].range.location
      let following = words[gap.upperBound].range.location
      return repairs.contains { slot in
        let markerEnd = NSMaxRange(slot)
        guard start >= slot.location, start < markerEnd, following >= markerEnd else { return false }
        // Greedy alignment can retain 周 in 周六, then skip the shared 周 in 周日.
        let overlap = gap.drop(while: { words[$0].range.location < markerEnd })
        return proposed[..<next].suffix(overlap.count).elementsEqual(tokens[overlap])
      }
    }

    var next = 0
    var gapStart = 0
    for (index, token) in tokens.enumerated() where next < proposed.count {
      let candidate = proposed[next]
      let spelling = spellings.contains(candidate) && candidate.count >= 4 && token.count >= 4
        && candidate.utf8.allSatisfy { (97...122).contains($0) }
        && token.utf8.allSatisfy { (97...122).contains($0) }
        && BilingualText.distance(token, candidate) <= 2
      if token == candidate || spelling {
        guard canOmit(gapStart..<index, at: next) else { return source }
        gapStart = index + 1
        next += 1
      }
    }
    return next == proposed.count && canOmit(gapStart..<tokens.count, at: next) ? edited : source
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
