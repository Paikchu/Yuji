import Foundation

enum DictationList {
  private static let chinese = ["一", "二", "三", "四", "五", "六", "七", "八", "九", "十"]
  private static let english = [
    "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth",
  ]

  // Consume quoted text as one match so ordinals within a quotation never start a list.
  private static let markers = try! NSRegularExpression(pattern: #"""
    (?ix)
    "[^"]*(?:"|$) | “[^”]*(?:”|$) | ‘[^’]*(?:’|$) | 「[^」]*(?:」|$) | 『[^』]*(?:』|$)
    | 《[^》]*(?:》|$) | (?<![\p{L}\p{N}])'(?:[^']|'(?=\p{L}))*(?:'|$)
    | (?:^|(?<=[。.!！?？：:，,、;；]))\h*
      (?:
        第([一二三四五六七八九十百]+)[点點项項条條步]?[，,、：:]
        | (first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth)[，,:：]
        | (第?[一二三四五六七八九十百]+[点點项項条條步]?是 | (?<![0-9]\.)[0-9]+(?:、|[.)](?=[\s\p{Han}])))
      )\h*
    """#)

  static func apply(to source: String) -> String {
    guard let start = source.first, !start.isWhitespace, !"#>*+-".contains(start),
      !source.contains(where: \.isNewline), !source.contains("`")
    else { return source }

    let range = NSRange(source.startIndex..., in: source)
    var markersFound: [Range<String.Index>] = []
    var family: Int?
    for match in markers.matches(in: source, range: range) {
      // A predicate such as 一是奇数 or existing numeric markup must survive verbatim.
      if match.range(at: 3).location != NSNotFound { return source }
      let group = match.range(at: 1).location == NSNotFound ? 2 : 1
      guard let tokenRange = Range(match.range(at: group), in: source) else { continue }
      if let family, family != group { return source }
      family = group
      let token = String(source[tokenRange]).lowercased()
      let ordinals = group == 1 ? chinese : english
      guard ordinals.firstIndex(of: token) == markersFound.count else { return source }
      guard let markerRange = Range(match.range, in: source) else { return source }
      markersFound.append(markerRange)
    }
    guard markersFound.count >= 2, let first = markersFound.first else { return source }

    var lines: [String] = []
    let introduction = source[..<first.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    if !introduction.isEmpty { lines.append(introduction) }
    for (index, marker) in markersFound.enumerated() {
      let nextStart = index + 1 < markersFound.count ? markersFound[index + 1].lowerBound : source.endIndex
      var item = source[marker.upperBound..<nextStart].trimmingCharacters(in: .whitespacesAndNewlines)
      if index + 1 < markersFound.count, let last = item.last, "，,；;、".contains(last) {
        item.removeLast()
      }
      guard item.rangeOfCharacter(from: .alphanumerics) != nil else { return source }
      lines.append("\(index + 1). \(item)")
    }
    return lines.joined(separator: "\n")
  }
}
