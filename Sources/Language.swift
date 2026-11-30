import Foundation

enum BilingualText {
  static func withoutFinalPeriod(_ text: String) -> String {
    guard text.hasSuffix("。") || (text.hasSuffix(".") && !text.hasSuffix(".."))
    else { return text }
    return String(text.dropLast())
  }

  static let days = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
  static let hanDays = ["一", "二", "三", "四", "五", "六", "日"]
  private static let dayPattern =
    #"(?:星期|周|礼拜|禮拜|週)[一二三四五六日天]|\b(?:Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday)s?\b"#
  static func matches(_ pattern: String, _ text: String) -> [NSTextCheckingResult] {
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
      return []
    }
    return regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
  }
  private static func dayIndex(_ s: String) -> Int? {
    if let last = s.last, let i = hanDays.firstIndex(of: String(last)) { return i }
    if s.last == "天" { return 6 }
    return days.firstIndex { s.lowercased().hasPrefix($0.lowercased()) }
  }
  struct TranslationInput {
    let text: String
    let anchors: [(String, String)]
    func restored(_ output: String) -> String? {
      var result = output
      for (key, word) in anchors {
        guard result.components(separatedBy: key).count == 2 else { return nil }
        result = result.replacingOccurrences(of: key, with: word)
      }
      guard !result.contains("⟦"), !result.contains("⟧") else { return nil }
      return result.replacingOccurrences(
        of: #"(?<=[\p{Han}]) +(?=[\p{Han}])"#, with: "", options: .regularExpression)
    }
  }
  static func translationInput(_ text: String, target: String) -> TranslationInput {
    let changed = NSMutableString(string: text)
    var map: [(String, String)] = []
    for (i, m) in matches(dayPattern, text).enumerated().reversed() {
      let word = (text as NSString).substring(with: m.range)
      guard let index = dayIndex(word) else { continue }
      let key = "⟦D\(i+1)⟧"
      guard !text.contains(key) else { continue }
      changed.replaceCharacters(in: m.range, with: key)
      map.append((key, target == "English" ? days[index] : "周" + hanDays[index]))
    }
    return TranslationInput(text: changed as String, anchors: map)
  }
  static func preserveTimePrecision(_ output: String, source: String, target: String) -> String {
    let part =
      #"凌晨|清晨|早上|早晨|上午|中午|下午|傍晚|晚上|午夜|morning|noon|afternoon|evening|night|\b[ap]\.?m\.?\b|\b(?:1[3-9]|2[0-3]):\d\d\b"#
    guard matches(part, source).isEmpty else { return output }
    let pattern =
      target == "English"
      ? #"(?<=\d)\s*[ap]\.?m\.?\b"# : #"(?:上午|早上|下午|晚上)(?=[零一二两三四五六七八九十\d]+[点點时時：:])"#
    return output.replacingOccurrences(
      of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
  }
  static func canonicalTerms(_ text: String, terms: [String]) -> String {
    guard !terms.isEmpty else { return text }
    let pattern = #"[A-Za-z][A-Za-z0-9.+#_-]*(?:[ \t]+[A-Za-z][A-Za-z0-9.+#_-]*)*"#
    let tech = !matches("接口|文档|文檔|配置|版本|部署|框架|開發|开发|客户端|项目|模型|API|SDK|repository", text).isEmpty
    let names = terms.map { ($0, $0.lowercased().filter { $0.isLetter || $0.isNumber }) }.filter {
      !$0.1.isEmpty
    }
    let output = NSMutableString(string: text)
    for run in matches(pattern, text).reversed() {
      let spoken = (text as NSString).substring(with: run.range)
      let lexical = spoken.trimmingCharacters(in: CharacterSet(charactersIn: ".,"))
      let key = lexical.lowercased().filter { $0.isLetter || $0.isNumber }
      if key.isEmpty || key.count > 38 { continue }
      let scored = names.compactMap { (name: String, token: String) -> (String, Int)? in
        guard abs(token.count - key.count) <= 2 else { return nil }
        if token == key { return (name, 0) }
        guard tech, key.count >= 5, token.count >= 5 else { return nil }
        return (name, distance(key, token))
      }.sorted { $0.1 < $1.1 }
      guard let best = scored.first, best.1 <= min(2, key.count / 3),
        scored.count == 1 || scored[1].1 > best.1
      else { continue }
      let whereWord = (spoken as NSString).range(of: lexical)
      output.replaceCharacters(
        in: NSRange(location: run.range.location + whereWord.location, length: whereWord.length),
        with: best.0)
    }
    return output as String
  }
  private static func distance(_ lhs: String, _ rhs: String) -> Int {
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

extension BilingualText {
  static func tidy(_ input: String) -> String {
    var text =
      input.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? input
    text = text.replacingOccurrences(
      of: #"^(?:(?:嗯+|呃+|um+|uh+)[,，。.\s]+)+"#, with: "",
      options: [.regularExpression, .caseInsensitive])
    let hourCN = #"(?:凌晨|早上|上午|中午|下午|晚上)?[一二两三四五六七八九十零\d：:]+(?:点|时)(?:半|[一二三四五六七八九十零\d]+分)?"#
    let dateCN = #"(?:周|星期|礼拜)[一二三四五六日天](?:"# + hourCN + #")?"#
    let dateEN =
      #"(?:Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday)(?:\s+at\s+(?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|\d+(?::\d\d)?)(?:\s*(?:[ap]\.?m\.?))?)?"#
    let fixes = [
      (dateCN, #"[\s，,。；;]*(?:不对|说错了|口误)[，,。\s]*(?:改到|改成|应该是|是)?\s*"#),
      (
        dateEN, #"[\s.,;]+(?:actually|no|sorry|i mean)[\s,]*(?:make that\s+|change (?:it )?to\s+)?"#
      ),
    ]
    for (date, cue) in fixes {
      guard let correction = matches(cue + "(" + date + ")", text).last else { continue }
      let ns = text as NSString
      let prefix = ns.substring(to: correction.range.location)
      guard let previous = matches(date, prefix).last else { continue }
      let nextDate = ns.substring(with: correction.range(at: 1))
      let tail = ns.substring(from: NSMaxRange(correction.range))
      let changed = NSMutableString(string: prefix)
      changed.replaceCharacters(in: previous.range, with: nextDate)
      text = (changed as String) + tail
    }
    text = formatList(text)
    return typography(text)
  }
  static func typography(_ input: String) -> String {
    input.replacingOccurrences(
      of: #"(?<=\p{Han})(?=[A-Za-z])|(?<=[A-Za-z])(?=\p{Han})"#, with: " ",
      options: .regularExpression
    )
    .trimmingCharacters(in: .whitespacesAndNewlines)
  }
  private static func formatList(_ text: String) -> String {
    let p =
      #"(?:^|[。；;:：，,.!?]\s*)(?:and\s+)?(第一|第二|第三|第四|第五|first|second|third|fourth|fifth|the first thing is)[、，,:：\s]+"#
    let marks = matches(p, text)
    let values = [
      "第一": 1, "第二": 2, "第三": 3, "第四": 4, "第五": 5, "first": 1, "second": 2, "third": 3, "fourth": 4,
      "fifth": 5, "the first thing is": 1,
    ]
    let ns = text as NSString
    guard marks.count >= 2,
      marks.enumerated().allSatisfy({ idx, mark in
        values[ns.substring(with: mark.range(at: 1)).lowercased()] == idx + 1
      })
    else { return text }
    var lines: [String] = []
    let prefix = ns.substring(to: marks[0].range(at: 1).location).trimmingCharacters(
      in: .whitespacesAndNewlines)
    if !prefix.isEmpty { lines.append(prefix) }
    for (i, mark) in marks.enumerated() {
      let begin = NSMaxRange(mark.range)
      let end = i + 1 < marks.count ? marks[i + 1].range.location : ns.length
      let item = ns.substring(with: NSRange(location: begin, length: end - begin))
        .trimmingCharacters(in: .whitespacesAndNewlines)
      var formatted = item
      if let first = formatted.first, first.isASCII,
        formatted.range(of: #"^[a-z]+(?:\s|$)"#, options: .regularExpression) != nil
      {
        formatted = first.uppercased() + formatted.dropFirst()
      }
      if text.hasSuffix("。"), !formatted.hasSuffix("。") { formatted += "。" }
      if text.hasSuffix("."), !formatted.hasSuffix(".") { formatted += "." }
      lines.append("\(i+1). " + formatted)
    }
    return lines.joined(separator: "\n")
  }
}
