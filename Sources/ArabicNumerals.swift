import Foundation

enum ArabicNumerals {
  private static let digit = "零〇一二两三四五六七八九"
  private static let digits = Array("零一二三四五六七八九")
  private static let hanNumber = "[" + digit + "十百千万亿]+(?:点[" + digit + "]+)?"
  private static let value = "(?:[正负]?" + hanNumber + "|[-+正负]?[0-9]+(?:\\.[0-9]+)?)"
  private static let integer = "(?:[" + digit + "十百千]+|[0-9]+)"
  private static let boundary = "(?<![a-zA-Z0-9_./" + digit + "十百千万亿点正负几])"
  private static let units = "个百分点|摄氏度|华氏度|毫秒|微秒|纳秒|人民币|美元|欧元|日元|英镑|港元|元|块钱|公里|千米|厘米|毫米|平方米|毫升|公斤|千克|毫克|克|斤|千瓦时|千瓦|度电|小时|分钟|秒钟|秒|个月|星期|周|年|天|个|件|份|枚|张|台|辆|盒|箱|次|页|本|套|吨|升|米|家|笔|票|倍|款"
  private static let period = "(?:凌晨|清晨|早上|上午|中午|下午|傍晚|晚上|夜里)"
  private static let day = "(?:(?:上|下|这|本)?(?:周|星期|礼拜)[一二三四五六日天]|今天|明天|后天|昨天|前天)"

  private static func pattern(_ text: String) -> NSRegularExpression {
    try! NSRegularExpression(pattern: text)
  }

  private static let literals = pattern(#""(?:\\.|[^"\\])*(?:"|$)|“[^”]*(?:”|$)|‘[^’]*(?:’|$)|「[^」]*(?:」|$)|『[^』]*(?:』|$)|《[^》]*(?:》|$)|\x60[^\x60]*(?:\x60|$)|(?<![a-zA-Z])'[^'\n]*(?:'(?![a-zA-Z])|$)|三天两头|五台山|十年树木|百年树人"#)
  private static let percent = pattern(boundary + "(?<sign>[正负]?)百分之(?<value>" + value + ")(?![" + digit + "十百千万亿点几多来余0-9])")
  private static let date = pattern(boundary + "(?:(?<year>[" + digit + "]{4}|[0-9]{4})年(?:"
    + "(?<month>" + integer + ")月)?|(?<onlyMonth>" + integer + ")月)(?:(?<day>" + integer + ")[日号])?")
  private static let quantity = pattern(boundary + "(?<value>" + value + ")(?:(?:至|到|～|~|—)(?<last>" + value
    + "))?(?<scale>[万亿])?\\h*(?<unit>" + units + ")")
  private static let clock = pattern(boundary + "(?<day>" + day + ")?(?<period>" + period + ")?(?<hour>" + integer
    + ")点(?:(?<part>半|[一三]刻)|(?<minute>" + integer + ")分?(?:钟)?|钟)?(?![" + digit + "十百千万亿点0-9])")
  private static let cue = "(?:总数|数量|金额|预算|费用|成本|总价|总计|合计|累计|共计|一共|共)(?:为|是|有|达|计|保持在|维持在|设为|达到)?"
  private static let labeledValue = pattern(cue + "(?<value>" + value + ")(?=$|[\\s，。！？、；,.!?;]|左右|以上|以下)")
  private static let genericClassifiers: Set<String> = ["个", "件", "份", "本", "家", "次", "张", "位", "款", "套", "台", "辆", "盒", "箱", "笔", "枚"]
  private static let signedDecimal = pattern(boundary + "(?<value>[正负][" + digit + "十百千万亿]+点[" + digit + "]+)(?![" + digit + "十百千万亿点0-9])")

  static func format(_ text: String) -> String {
    guard text.rangeOfCharacter(from: CharacterSet(charactersIn: digit + "十百千万亿正负"))
      != nil else { return text }
    let original = text as NSString
    let full = NSRange(location: 0, length: original.length)
    let occupied = NSMutableIndexSet()
    for literal in literals.matches(in: text, range: full) { occupied.add(in: literal.range) }
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: "zh_CN")
    formatter.numberStyle = .spellOut
    var edits: [(NSRange, String)] = []

    func process(_ expression: NSRegularExpression,
      _ replacement: (NSTextCheckingResult) -> String?) {
      for match in expression.matches(in: text, range: full) where !occupied.intersects(in: match.range) {
        if let result = replacement(match) {
          occupied.add(in: match.range)
          if original.substring(with: match.range) != result { edits.append((match.range, result)) }
        }
      }
    }
    func group(_ match: NSTextCheckingResult, _ name: String) -> String? {
      let r = match.range(withName: name)
      return r.location == NSNotFound ? nil : original.substring(with: r)
    }
    func converted(_ raw: String) -> String? {
      if raw.first?.isASCII == true { return raw }
      let sign = raw.hasPrefix("负") ? "-" : raw.hasPrefix("正") ? "+" : ""
      let unsigned = sign.isEmpty ? raw : String(raw.dropFirst())
      if unsigned.first?.isASCII == true { return sign + unsigned }
      let magnitude = ["万", "亿"].contains(String(unsigned.suffix(1))) ? String(unsigned.suffix(1)) : ""
      let core = magnitude.isEmpty ? unsigned : String(unsigned.dropLast())
      let parts = core.components(separatedBy: "点")
      guard (1...2).contains(parts.count), let number = formatter.number(from: parts[0].replacingOccurrences(of: "〇", with: "零")),
        let canonical = formatter.string(from: number),
        normalized(canonical) == normalized(parts[0]) else { return nil }
      let whole = NSDecimalNumber(decimal: number.decimalValue).stringValue
      if parts.count == 1 { return sign + whole + magnitude }
      guard let decimals = digitString(parts[1]) else { return nil }
      return sign + whole + "." + decimals + magnitude
    }
    func replacing(_ match: NSTextCheckingResult, _ groups: [(String, String)]) -> String {
      let segment = NSMutableString(string: original.substring(with: match.range))
      for (name, result) in groups.reversed() {
        let r = match.range(withName: name)
        segment.replaceCharacters(in: NSRange(location: r.location - match.range.location, length: r.length), with: result)
      }
      return segment as String
    }

    process(percent) { m in
      guard let raw = group(m, "value"), let number = converted(raw) else { return nil }
      let sign = group(m, "sign") ?? ""
      guard sign.isEmpty || !(raw.hasPrefix("正") || raw.hasPrefix("负") || raw.hasPrefix("-") || raw.hasPrefix("+")) else { return nil }
      return (sign == "负" ? "-" : sign == "正" ? "+" : "") + number + "%"
    }
    process(date) { m in
      var groups: [(String, String)] = []
      if let y = group(m, "year") {
        guard let digits = digitString(y), (1000...9999).contains(Int(digits) ?? 0) else { return nil }
        groups.append(("year", digits))
      }
      for (name, maximum) in [("month", 12), ("onlyMonth", 12), ("day", 31)] {
        if let raw = group(m, name) {
          guard let digits = converted(raw), (1...maximum).contains(Int(digits) ?? 0) else { return nil }
          groups.append((name, digits))
        }
      }
      if groups.count == 1 && groups.first?.0 == "onlyMonth" {
        let tail = original.substring(from: NSMaxRange(m.range))
        // A month by itself can form part of a name such as 五月花.
        guard tail.isEmpty || tail.range(of: #"^(?:[\s，。！？、；,.!?;]|份|初|末|底|上旬|中旬|下旬|以来|之前|之后)"#, options: .regularExpression) != nil else { return nil }
      }
      return replacing(m, groups)
    }
    process(quantity) { m in
      guard let raw = group(m, "value"), let number = converted(raw) else { return nil }
      if raw == "一", group(m, "scale") == nil, group(m, "last") == nil,
        let unit = group(m, "unit"), genericClassifiers.contains(unit) {
        let prefix = original.substring(to: m.range.location)
        guard prefix.range(of: cue + "$", options: .regularExpression) != nil else { return nil }
      }
      var groups = [("value", number)]
      if let raw = group(m, "last") {
        guard let last = converted(raw) else { return nil }
        groups.append(("last", last))
      }
      return replacing(m, groups)
    }
    let decimal = pattern("(?:利率|阈值|数值|比例|系数|参数|价格|比率)(?:改为|改成|设为|设置为|为|是)?(?<value>" + hanNumber + ")")
    process(decimal) { m in
      guard let raw = group(m, "value"), raw.contains("点"), let number = converted(raw) else { return nil }
      return replacing(m, [("value", number)])
    }
    var previousClockEnd: Int?
    process(clock) { m in
      guard let raw = group(m, "hour"), let hour = converted(raw), (0...23).contains(Int(hour) ?? -1) else { return nil }
      var groups = [("hour", hour)]
      if let raw = group(m, "minute") {
        guard let minute = converted(raw), (0...59).contains(Int(minute) ?? -1) else { return nil }
        groups.append(("minute", minute))
      }
      if group(m, "day") == nil && group(m, "period") == nil && group(m, "part") == nil {
        let prefix = original.substring(to: m.range.location)
        let suffix = original.substring(from: NSMaxRange(m.range))
        let hasTimeUnit = ["钟", "分"].contains { original.substring(with: m.range).hasSuffix($0) }
        // A bare replacement hour inherits its time context from the preceding clock.
        // Normalize both so the fidelity check can verify the final value.
        let restatedHour = previousClockEnd.map { end in
          let gap = original.substring(with: NSRange(location: end, length: m.range.location - end))
          return gap.range(of: #"^[^，,。！？.!?\n]*[，,。]\s*(?:不对|(?:我)?说错了)[，,]?\s*$"#,
            options: .regularExpression) != nil
            && suffix.range(of: #"^\s*(?:[，,。！？.!?]|$)"#, options: .regularExpression) != nil
        } ?? false
        guard hasTimeUnit || restatedHour || prefix.range(of: #"(?:从|在|到|约|定于|时间是|改成|改为)$"#, options: .regularExpression) != nil
          || suffix.range(of: #"^(?:开会|见面|集合|出发|到达|截止|交付|开始|结束)"#, options: .regularExpression) != nil
        else { return nil }
      }
      previousClockEnd = NSMaxRange(m.range)
      return replacing(m, groups)
    }
    process(labeledValue) { m in
      guard let number = group(m, "value").flatMap(converted) else { return nil }
      return replacing(m, [("value", number)])
    }
    process(signedDecimal) { group($0, "value").flatMap(converted) }
    let result = NSMutableString(string: text)
    for (range, replacement) in edits.sorted(by: { $0.0.location > $1.0.location }) {
      result.replaceCharacters(in: range, with: replacement)
    }
    return result as String
  }

  private static func normalized(_ value: String) -> String {
    value.replacingOccurrences(of: "〇", with: "零").replacingOccurrences(of: "两", with: "二")
  }

  private static func digitString(_ raw: String) -> String? {
    var result = ""
    for digit in normalized(raw) {
      if digit.isASCII && digit.isNumber { result.append(digit) }
      else if let index = digits.firstIndex(of: digit) { result.append(String(index)) }
      else { return nil }
    }
    return result.isEmpty ? nil : result
  }
}
