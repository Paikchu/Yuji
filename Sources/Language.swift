import Foundation

enum DictationFidelity {
  private static let word = try! NSRegularExpression(
    pattern: #"\p{Han}|[a-z]+(?:['’][a-z]+)*|[0-9]+(?:[.:][0-9]+)*%?|[\p{L}\p{N}]"#)
  private static let listNumber = try! NSRegularExpression(pattern: #"(?m)^\h*[0-9]+[.)、]\h+"#)
  private static let negative = try! NSRegularExpression(
    pattern: #"不是|不会|不要|不能|没有|不得|不用|不许|不可|别|勿|未|\b(?:no(?=\s+[a-z])|not|never|without|[a-z]+n['’]t)\b"#)

  static func accept(_ edited: String, source: String, hints: String) -> String {
    guard edited != "=", edited != source else { return source }
    let original = source.precomposedStringWithCompatibilityMapping.lowercased()
    let draft = edited.precomposedStringWithCompatibilityMapping.lowercased()
    if original.hasSuffix("?") && !draft.hasSuffix("?") { return source }
    let range = NSRange(draft.startIndex..., in: draft)
    let content = listNumber.stringByReplacingMatches(in: draft, range: range, withTemplate: "")
    let proposed = matches(word, in: content)
    guard !proposed.isEmpty, matches(negative, in: original) == matches(negative, in: content) else {
      return source
    }
    // Personal preferences may supply new spellings, tone or number formats.
    if !hints.isEmpty { return edited }
    // Plain dictation permits punctuation changes and deletions. New words, values or reordered
    // facts need evidence beyond a text-only model, so retain the original in those cases.
    var index = 0
    for token in matches(word, in: original) where token == proposed[index] {
      index += 1
      if index == proposed.count { return edited }
    }
    return source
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
