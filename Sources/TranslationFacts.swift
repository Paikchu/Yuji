import Foundation

/// The model translates the sentence; the clock, weekday and amount are checked against the speech.
struct TranslationFacts {
  enum Outcome: Equatable {
    case translated(String), original(String)
  }

  private let original: String
  let sourceForTranslation: String
  private let facts: [Fact]

  init(_ source: String) {
    original = source
    sourceForTranslation = Self.resolveCorrections(source)
    facts = Self.extract(sourceForTranslation)
  }

  var hasMultipleAssignments: Bool {
    let amountCount = facts.filter { $0.isAmount }.count
    return amountCount > 1 || facts.count - amountCount > 1
  }

  func guidance(target: String) -> String {
    let values = target == "English" ? facts.map(\.english) : facts.map(\.chinese)
    guard !values.isEmpty else { return "" }
    return "The following facts are fixed. Use these exact target-language values with the original items in the same clause order: "
      + values.joined(separator: "; ") + ". A clock without a day period must stay unqualified."
  }

  func protectedTranslation(target: String) -> (source: String, restore: (String) -> String?) {
    var prefix = "ZXFACT"
    while sourceForTranslation.range(of: prefix, options: .caseInsensitive) != nil { prefix += "Z" }
    let masked = NSMutableString(string: sourceForTranslation)
    let markers = facts.indices.map { prefix + String($0) + "QZ" }
    for index in facts.indices.reversed() {
      let range = facts[index].range
      let matched = (sourceForTranslation as NSString).substring(with: range)
      let stripped = matched.trimmingCharacters(in: .whitespacesAndNewlines)
      let inner = (matched as NSString).range(of: stripped)
      masked.replaceCharacters(in: NSRange(location: range.location + inner.location, length: inner.length), with: markers[index])
    }
    let values = target == "English" ? facts.map(\.english) : facts.map(\.chinese)
    return (masked as String, { output in
      var result = output
      for (marker, value) in zip(markers, values) {
        let parts = result.components(separatedBy: marker)
        guard parts.count == 2 else { return nil }
        result = parts.joined(separator: value)
      }
      guard result.range(of: prefix, options: .caseInsensitive) == nil else { return nil }
      return result
    })
  }

  func discrepancy(in translation: String) -> String? {
    let proposed = Self.extract(translation)
    // A weekday and its hour are compared together. Keep the sequence within each family
    // so an amount cannot silently migrate to the next clause during translation.
    for amount in [false, true] {
      let expected = facts.filter { $0.isAmount == amount }
      let actual = proposed.filter { $0.isAmount == amount }
      if expected.map(\.identity) != actual.map(\.identity) {
        let label = amount ? "amounts" : "weekdays and times"
        let required = expected.isEmpty ? "none" : expected.map(\.english).joined(separator: "; ")
        let received = actual.isEmpty ? "none" : actual.map(\.english).joined(separator: "; ")
        return "Expected \(label) in speaking order: \(required). Found: \(received)."
      }
    }
    return nil
  }

  func verifiedTranslation(verifyBindings: (String) async throws -> Bool = { _ in true },
    _ generate: (_ source: String, _ retryReason: String?) async throws -> String?
  ) async throws -> Outcome {
    var issue: String?
    for _ in 0..<2 {
      try Task.checkCancellation()
      guard let draft = try await generate(sourceForTranslation, issue) else { return .original(original) }
      issue = discrepancy(in: draft)
      if issue == nil {
        if hasMultipleAssignments {
          if try await !verifyBindings(draft) {
            issue = "Keep each amount and scheduled time with the same person, event or item as in the source."
            continue
          }
        }
        return .translated(draft)
      }
    }
    return .original(original)
  }

  private struct Fact {
    let identity, english, chinese: String
    let range: NSRange
    var isAmount: Bool { identity.hasPrefix("amount|") }
  }

  private static let days = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
  private static let hanDays = ["一", "二", "三", "四", "五", "六", "日"]
  private static let weekday = #"(?:(?:上上|下下|上|下|本|这)(?:个)?)?(?:周|星期|礼拜)[一二三四五六日天]|(?:前天|昨天|今天|明天|后天)|\b(?:(?:this|next|last)\s+)?(?:Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday)\b|\b(?:the day before yesterday|the day after tomorrow|today|tomorrow|yesterday)\b"#
  private static let hanHour = #"[零〇一二两三四五六七八九十]{1,3}|[0-9]{1,2}"#
  private static let enHour = #"twelve|eleven|ten|nine|eight|seven|six|five|four|three|two|one|[0-9]{1,2}"#
  private static let period = #"(?<![a-z])(?:a\.?m\.?|p\.?m\.?|(?:in the )?(?:early morning|morning|afternoon|evening)|(?:at )?(?:night|noon))(?![a-z])|早上|上午|凌晨|下午|晚上|中午"#
  private static let chineseClock = #"(?:凌晨|上午|早上|中午|下午|晚上)?\s*(?:"# + hanHour
    + #")(?:点|時|时)(?:半|一刻|三刻|(?:[0-9]{1,2}|[零〇一二两三四五六七八九十]{1,3})分?)?(?![零〇一二两三四五六七八九十百千万亿0-9]|\s*(?:"# + currency + "))"
  private static let explicitClock = #"(?:上午|下午|早上|晚上|凌晨|中午)?[0-9]{1,2}[:：][0-9]{2}(?:\s*(?:"# + period
    + #"))?|(?<![a-z0-9])(?:"# + enHour + #")\s*(?:o['’]clock(?:\s+(?:"# + period
    + #"))?|(?:"# + period + #"))|"# + chineseClock
  private static let minuteWords = #"(?:(?:oh |zero )(?:one|two|three|four|five|six|seven|eight|nine)|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|(?:twenty|thirty|forty|fifty)(?:[ -](?:one|two|three|four|five|six|seven|eight|nine))?)(?![a-z])"#
  private static let spokenMinutes = regex("(?:" + enHour + #")[ -]+(?<minutes>"# + minuteWords + ")")
  private static let spokenClock = "(?<![a-z0-9])(?:" + enHour + ")[ -]+" + minuteWords + "(?:\\s*(?:" + period + "))?"
  private static let bareAt = #"\bat[ \t]+(?:"# + enHour + #")(?![a-z0-9]|\.[0-9]|[ -]+(?:hundred|thousand|million|billion|percent|dollars?|euros?|pounds?))"#
  private static let clock = "(?:(?:\\bat\\s+)?(?:" + spokenClock + "|" + explicitClock + ")|(?:morning|afternoon|evening) at (?:" + enHour + ")(?::[0-9]{2})?|" + bareAt + ")"
  private static let day = "(?:" + weekday + ")"
  private static let adjacent = #"[ \t]*(?:[,，][ \t]*)?(?:at[ \t]+|on[ \t]+|的[ \t]*)?"#
  private static let schedule = regex(
    "(?:(?<prefixPeriod>" + period + #")[ \t]*)?(?:"# + "(?<dayBefore>" + day + ")" + adjacent
      + "(?<timeAfter>" + clock + "|at[ \t]+(?:" + enHour + #")(?![a-z0-9]))"#
      + "|(?<timeBefore>" + clock + ")" + adjacent + "(?<dayAfter>" + day + ")"
      + "|(?<dayOnly>" + day + ")|(?<timeOnly>" + clock + #"))(?:[ \t]*(?<suffixPeriod>"# + period + "))?")
  private static let clockValue = regex("(?:" + enHour + "|" + hanHour + ")")
  private static let minutes = regex(#"(?:[:：]|[点時时])([0-9]{1,2}|[零〇一二两三四五六七八九十]{1,3})"#)
  private static let periodMatch = regex(period)
  // A day period can also stand on its own. Bare English “am” is usually a verb.
  private static let standalonePeriod = regex(#"上午|早上|下午|中午|晚上|凌晨|\b(?:early morning|morning|afternoon|noon|evening|night)\b"#)
  private static let correction = regex(#"^\s*[,，。;；-]\s*(?:(?:不对|(?:我)?说错了)\s*[,，]?\s*(?:改到|改成|改为|换到|应该是|是)?|(?:no|sorry|actually)\s*,?\s*(?:make that|I mean)?|(?:make that|I mean))\s*$"#)
  private static let hypothetical = regex(#"如果|假如|假设|举例|比如|例如|原话|原定|[他她你]说|\b(?:if|suppose|said|quote|example)\b"#)
  // The withdrawn slot is still meaningful when the speaker refers back to it.
  private static let refersToEarlierSlot = regex(#"原来|原先|原本|原定|原时间|原计划|前者|之前的|先前的|第一个|备选|备用|后备|兜底|\b(?:original|former|previous|earlier|first (?:slot|time|option)|back[ -]?up|fallback)\b"#)
  private static let quoted = regex(#""[^"]*"|“[^”]*”|‘[^’]*’|「[^」]*」|『[^』]*』|\x60[^\x60]*\x60|(?<![a-z])'[^']+'(?![a-z])"#)

  private static func regex(_ pattern: String) -> NSRegularExpression {
    try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
  }

  private static func resolveCorrections(_ source: String) -> String {
    let text = source as NSString
    let range = NSRange(location: 0, length: text.length)
    let slots = schedules(in: text)
    guard slots.count >= 2, hypothetical.firstMatch(in: source, range: range) == nil else { return source }
    let quotations = quoted.matches(in: source, range: range)
    let corrected = NSMutableString(string: source)
    for (old, new) in zip(slots, slots.dropFirst()).reversed() {
      let gap = NSRange(location: NSMaxRange(old.range), length: new.range.location - NSMaxRange(old.range))
      let phrase = text.substring(with: gap)
      let remainder = NSRange(location: NSMaxRange(new.range), length: text.length - NSMaxRange(new.range))
      guard correction.firstMatch(in: phrase, range: NSRange(phrase.startIndex..., in: phrase)) != nil,
        refersToEarlierSlot.firstMatch(in: source, range: remainder) == nil,
        // Never discard an hour or a weekday whose replacement is unspecified.
        old.identity.components(separatedBy: "|").first == new.identity.components(separatedBy: "|").first,
        !quotations.contains(where: { NSIntersectionRange($0.range, NSUnionRange(old.range, new.range)).length > 0 })
      else { continue }
      corrected.deleteCharacters(in: NSUnionRange(old.range, gap))
    }
    return corrected as String
  }

  private static func dayNames(_ word: String) -> (String, String) {
    let lower = word.lowercased()
    for (english, chinese) in [("the day before yesterday", "前天"), ("yesterday", "昨天"),
      ("today", "今天"), ("tomorrow", "明天"), ("the day after tomorrow", "后天")] {
      if lower == english || word == chinese { return (english, chinese) }
    }
    let index = days.firstIndex(where: { lower.hasSuffix($0.lowercased()) })
      ?? hanDays.firstIndex(of: word.hasSuffix("天") ? "日" : String(word.suffix(1)))!
    let offsets = [("下下", "week after next, "), ("上上", "week before last, "),
      ("下", "next "), ("上", "last "), ("本", "this "), ("这", "this ")]
    let offset = offsets.first { lower.hasPrefix($0.0) || lower.hasPrefix($0.1) }
    let chinesePrefix = offset?.0 == "这" ? "本" : offset?.0 ?? ""
    return ((offset?.1 ?? "") + days[index], chinesePrefix + "周" + hanDays[index])
  }

  private static func periodNames(_ phrase: String) -> (String, String) {
    let word = phrase.lowercased().replacingOccurrences(of: "in the ", with: "")
    switch word {
    case "凌晨", "early morning": return ("early morning", "凌晨")
    case "上午", "早上", "morning": return ("morning", "上午")
    case "下午", "afternoon": return ("afternoon", "下午")
    case "中午", "noon": return ("noon", "中午")
    case "晚上", "evening", "at night", "night": return ("evening", "晚上")
    default: return word.hasPrefix("a") ? ("AM", "上午") : ("PM", "下午")
    }
  }

  private static func schedules(in text: NSString) -> [Fact] {
    schedule.matches(in: text as String, range: NSRange(location: 0, length: text.length)).compactMap { match in
      func capture(_ names: [String]) -> String? {
        for name in names {
          let r = match.range(withName: name)
          if r.location != NSNotFound { return text.substring(with: r).trimmingCharacters(in: .whitespaces) }
        }
        return nil
      }
      let dayWord = capture(["dayBefore", "dayAfter", "dayOnly"])
      let (enDay, zhDay) = dayWord.map(Self.dayNames) ?? ("", "")
      let outerPeriod = capture(["prefixPeriod", "suffixPeriod"])
      guard let time = capture(["timeBefore", "timeAfter", "timeOnly"]) else {
        let (enPeriod, zhPeriod) = outerPeriod.map(Self.periodNames) ?? ("", "")
        return Fact(identity: "day|" + enDay + enPeriod,
          english: [enDay, enPeriod].filter { !$0.isEmpty }.joined(separator: " "),
          chinese: zhDay + zhPeriod, range: match.range)
      }
      if dayWord == nil && time.lowercased().hasPrefix("at ") {
        let prefix = text.substring(to: match.range.location)
        if budgetPrefix.firstMatch(in: prefix, range: NSRange(prefix.startIndex..., in: prefix)) != nil { return nil }
      }
      if dayWord == nil && outerPeriod == nil && time.hasSuffix("点") {
        let prefix = text.substring(to: match.range.location)
        let suffix = text.substring(from: NSMaxRange(match.range))
        // Standalone “一点” can mean “a little”. Other bare values after 有/这/第 can count points.
        if time == "一点" && prefix.range(of: #"(?:约|在|到|从|下午|凌晨|上午|早上|晚上)$"#, options: .regularExpression) == nil
          && suffix.range(of: #"^(?:钟|开会|集合|出发|截止|交付)"#, options: .regularExpression) == nil { return nil }
        if prefix.range(of: #"(?:有|这|那|以下|第|提|注意|列)$"#, options: .regularExpression) != nil { return nil }
      }
      let tr = NSRange(time.startIndex..., in: time)
      let ns = time as NSString
      guard let hr = clockValue.firstMatch(in: time, range: tr),
        let hour = integer(ns.substring(with: hr.range)), (0...23).contains(hour) else { return nil }
      let minute: Int
      if time.contains("半") { minute = 30 }
      else if time.contains("三刻") { minute = 45 }
      else if time.contains("一刻") { minute = 15 }
      else if let m = minutes.firstMatch(in: time, range: tr) { minute = integer(ns.substring(with: m.range(at: 1))) ?? -1 }
      else if let m = spokenMinutes.firstMatch(in: time, range: tr) {
        let words = ns.substring(with: m.range(withName: "minutes")).lowercased()
        minute = integer(words.replacingOccurrences(of: #"^(oh|zero) "#, with: "", options: .regularExpression)) ?? -1
      }
      else { minute = 0 }
      guard (0..<60).contains(minute) else { return nil }
      let spokenPeriod = periodMatch.firstMatch(in: time, range: tr).map { ns.substring(with: $0.range) } ?? outerPeriod
      let daypart = spokenPeriod.map(Self.periodNames)
      let label = daypart.map { ["AM", "morning", "early morning"].contains($0.0) ? "AM" : "PM" }
        ?? (hour > 12 ? "PM" : hour == 0 ? "AM" : "")
      let twelveHour = hour % 12 == 0 ? 12 : hour % 12
      let clockText = String(format: "%d:%02d", twelveHour, minute)
      let kind = dayWord == nil ? "clock" : "schedule"
      let en = [enDay, clockText + (label.isEmpty ? "" : " " + label)].filter { !$0.isEmpty }.joined(separator: " at ")
      let zh = zhDay + (daypart?.1 ?? (label == "AM" ? "上午" : label == "PM" ? "下午" : ""))
        + String(twelveHour) + "点" + (minute == 0 ? "" : String(minute) + "分")
      return Fact(identity: kind + "|" + en, english: en, chinese: zh, range: match.range)
    }
  }

  private static let numeric = #"(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]+)?"#
  private static let numeral = #"zero|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|thousand|million|billion"#
  private static let scale = #"hundred|thousand|million|billion|[kmb](?![a-z])|万|亿|千|百"#
  private static let currency = #"美元|人民币|欧元|英镑|日元|日圆|块钱|元|(?:USD|CNY|RMB|EUR|GBP|JPY|yen|dollars?|yuan|euros?|pounds?)(?![a-z])"#
  private static let minorUnits = #"(?:\s+(?:and\s+)?(?<cents>[0-9]{1,2}|(?:"# + numeral
    + #")(?:[ -](?:"# + numeral + #"))*)\s+cents?\b)?"#
  private static let amounts = regex(#"(?<![a-z0-9])(?<sign>minus |negative |负|−|-)?(?<symbol>[$€£¥￥]|人民币|USD|CNY|RMB|EUR|GBP|JPY)?\s*(?<afterSign>−|-)?(?<value>(?:"# + numeric
    + #")(?:\s*(?:"# + scale + #"))?|(?:"# + numeral + #")(?:[ -]+(?:and[ -]+)?(?:"# + numeral
    + #"))*(?![a-z])|[零〇一二两三四五六七八九十百千万亿]+(?:点[零〇一二三四五六七八九]+[万亿千]?)?)(?:\s*(?<currency>"# + currency + ")" + minorUnits + ")?")
  private static let budgetPrefix = regex(#"(?:预算|金额|价格|费用|成本|budget|amount|cost|price)\s*(?:保持在|维持在|设为|为|是|在|at|of|is|to)?\s*$"#)

  private static func number(_ input: String) -> Decimal? {
    let raw = input.lowercased().replacingOccurrences(of: "〇", with: "零")
    if raw.first?.isNumber == true && raw.first?.isASCII == true {
      let clean = raw.replacingOccurrences(of: ",", with: "")
      let digits = clean.prefix { ($0.isASCII && $0.isNumber) || $0 == "." }
      guard let value = Decimal(string: String(digits), locale: Locale(identifier: "en_US_POSIX")) else { return nil }
      let suffix = clean.dropFirst(digits.count).trimmingCharacters(in: .whitespaces)
      let scales: [String: Decimal] = ["": 1, "百": 100, "hundred": 100, "千": 1000,
        "thousand": 1000, "k": 1000, "万": 10000, "million": 1000000, "m": 1000000,
        "亿": 100000000, "billion": 1000000000, "b": 1000000000]
      return scales[suffix].map { value * $0 }
    }
    if raw.contains("点"), let unit = raw.last, let magnitude = ["万": Decimal(10000), "千": 1000, "亿": 100000000][String(unit)] {
      return number(String(raw.dropLast())).map { $0 * magnitude }
    }
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: raw.first?.isASCII == true ? "en_US" : "zh_CN")
    formatter.numberStyle = .spellOut
    return formatter.number(from: raw)?.decimalValue
  }

  private static func integer(_ text: String) -> Int? {
    number(text).map { NSDecimalNumber(decimal: $0).intValue }
  }

  private static func extract(_ source: String) -> [Fact] {
    let text = source as NSString
    let slots = schedules(in: text)
    var result = slots
    for match in standalonePeriod.matches(in: source, range: NSRange(location: 0, length: text.length))
    where !slots.contains(where: { NSIntersectionRange(match.range, $0.range).length > 0 }) {
      let (en, zh) = periodNames(text.substring(with: match.range))
      result.append(Fact(identity: "period|" + zh, english: en, chinese: zh, range: match.range))
    }
    for m in amounts.matches(in: source, range: NSRange(location: 0, length: text.length)) {
      let vr = m.range(withName: "value")
      guard !slots.contains(where: { NSIntersectionRange(vr, $0.range).length > 0 }),
        let n = number(text.substring(with: vr)) else { continue }
      let start = max(0, m.range.location - 24)
      let prefix = text.substring(with: NSRange(location: start, length: m.range.location - start))
      guard n >= 1000 || m.range(withName: "symbol").location != NSNotFound
        || m.range(withName: "currency").location != NSNotFound
        || budgetPrefix.firstMatch(in: prefix, range: NSRange(prefix.startIndex..., in: prefix)) != nil
      else { continue }
      let isSigned = ["sign", "afterSign"].contains { m.range(withName: $0).location != NSNotFound }
      let minorRange = m.range(withName: "cents")
      let minor = minorRange.location == NSNotFound ? 0 : number(text.substring(with: minorRange)) ?? 0
      let magnitude = n + minor / 100
      let amount = isSigned ? -magnitude : magnitude
      let value = NSDecimalNumber(decimal: amount).stringValue
      let wan = amount / 10000
      let chinese = n >= 10000 && wan == Decimal(NSDecimalNumber(decimal: wan).int64Value)
        ? NSDecimalNumber(decimal: wan).stringValue + "万" : value
      let unitRange = [m.range(withName: "currency"), m.range(withName: "symbol")].first { $0.location != NSNotFound }
      let unit = unitRange.map { text.substring(with: $0).lowercased() } ?? ""
      let enUnit, zhUnit: String
      switch unit {
      case "": (enUnit, zhUnit) = ("", "")
      case "￥", "¥":
        result.append(Fact(identity: "amount|¥" + value, english: "¥" + value, chinese: "¥" + value, range: m.range))
        continue
      case "日元", "日圆", "jpy", "yen": (enUnit, zhUnit) = (" yen", "日元")
      case "$", "usd", "美元", "dollar", "dollars": (enUnit, zhUnit) = (" dollars", "美元")
      case "€", "eur", "欧元", "euro", "euros": (enUnit, zhUnit) = (" euros", "欧元")
      case "£", "gbp", "英镑", "pound", "pounds": (enUnit, zhUnit) = (" pounds", "英镑")
      default: (enUnit, zhUnit) = (" yuan", "元")
      }
      result.append(Fact(identity: "amount|" + value + enUnit, english: value + enUnit, chinese: chinese + zhUnit, range: m.range))
    }
    return result.sorted { $0.range.location < $1.range.location }
  }
}
