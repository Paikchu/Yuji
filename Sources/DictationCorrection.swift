import Foundation

enum DictationCorrection {
  private static let start = #"(?:^|(?<=[，,。！？.!?\n]))[ \t]*"#
  private static let end = #"(?=[ \t]*(?:$|[。.!！\n]))"#
  private static let filler = #"(?:(?:嗯|呃)[，,][ \t]*)?"#
  private static let repair = #"[ \t]*[，,。][ \t]*(?:不对|(?:我)?说错了)[ \t]*[，,]?[ \t]*"#
  private static let fields = ["offset", "week", "year", "date", "relative", "period", "clock"]

  private static func timeSlot(_ label: String) -> String {
    let number = #"(?:[零〇一二两三四五六七八九十]{1,3}|[0-9]{1,2})"#
    let week = #"(?<\#(label)offset>上上|下下|上|下|这|本)?(?<\#(label)week>(?:周|星期|礼拜)[一二三四五六日天])"#
    let date = #"(?<\#(label)year>[0-9]{4}年)?(?<\#(label)date>\#(number)月\#(number)[日号])"#
    let relative = #"(?<\#(label)relative>今天|明天|后天)"#
    let period = #"(?<\#(label)period>凌晨|早上|上午|中午|下午|晚上)"#
    let clock = #"(?<\#(label)clock>\#(number)[点时](?:半|一刻|三刻|\#(number)分)?|(?:[01]?[0-9]|2[0-3])[:：][0-5][0-9])"#
    return #"(?<\#(label)>(?:\#(week)|\#(date)|\#(relative))?\#(period)?\#(clock)?)"#
  }

  private static let schedule: NSRegularExpression = {
    let head = #"(?:(?:我们|咱们|我)?(?:这次|下次)?(?:的)?(?:会议|开会|评审会?|面试|会面|截止时间|交稿时间|时间)?(?:就)?(?:定在|约在|安排在|定于|在|是)?)"#
    let action = #"(?<action>开会|见面|交稿|交付|提交|截止|)"#
    return try! NSRegularExpression(pattern: start + filler + head + timeSlot("old") + action
      + repair + #"(?:改到|改成|改为|换到|应该是|是)?"# + timeSlot("new") + #"\k<action>"# + end)
  }()

  private static let rules: [NSRegularExpression] = {
    let recipient = #"(?:今天|明天|后天)?(?:我们|我|请)?(?:把|将)?(?:文件|附件|包裹|材料|资料)?"#
    let head = #"(?:\#(recipient)(?<verb>送到|发到|发送到|寄到)[ \t]*)"#
    let destinations = [#"[东南西北正侧后]门"#, #"[A-Za-z][A-Za-z0-9_-]{0,31}"#].map { slot in
      try! NSRegularExpression(pattern: start + filler + head + "(?<old>" + slot + ")"
        + repair + #"\k<verb>[ \t]*(?<new>"# + slot + ")" + end)
    }
    let englishHead = #"(?:(?:the (?:meeting|review|deadline) is (?:scheduled |set )?(?:for |on )?|(?:we meet|let us meet|let's meet) on )?)"#
    let weekday = #"(?:Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday)"#
    let english = try! NSRegularExpression(pattern: start + englishHead + "(?<old>" + weekday
      + #"),[ \t]*(?:(?:no|sorry),[ \t]*)?(?:make that|I mean)[ \t]+(?<new>"# + weekday + ")" + end,
      options: .caseInsensitive)
    return [schedule] + destinations + [english]
  }()

  // A quotation, hypothetical, or reported example may deliberately retain the withdrawn wording.
  private static let literalContext = try! NSRegularExpression(pattern: #"(?i)[“”‘’「」『』\"《》`]|(?<![\p{L}\p{N}])'|'(?![\p{L}\p{N}])|如果|假如|假设|要是|举例|比如|例如|原话|照抄|从前|以前|历史记录|原本|原定|上次说|[他她你]说|\b(?:if|suppose|said|quote|example)\b"#)
  private static let preserveVersions = try! NSRegularExpression(pattern: #"""
    (?ix) (?:逐字|照着我念的写)
    | (?:两|二|2)(?:个|种|次|份|句)?(?:版本|说法|回答|日期|句|天)(?:都|也)?(?:要)?(?:记|记录|保留|留下)
    | (?:保留|记录|记下)(?:这)?(?:两|二|2)(?:个|种|次|份)?(?:版本|说法|回答|日期)
    | \b(?:verbatim|word\s+for\s+word|(?:keep|include|record|preserve)\s+both)\b
    """#)

  static func preservesWording(_ source: String) -> Bool {
    let range = NSRange(source.startIndex..., in: source)
    return literalContext.firstMatch(in: source, range: range) != nil
      || preserveVersions.firstMatch(in: source, range: range) != nil
  }

  // Only discard an earlier value when the remaining speech is accounted for. An
  // unrestricted next sentence can refer back to either value ("keep the original").
  private static let independentTail = try! NSRegularExpression(pattern: #"""
    (?x) \A [\s。.!！]*
    (?:
      (?:请|请记得|记得) (?:带上|携带|准备好|打印)
      (?:第[一二三四五六七八九十0-9]+版|纸质版|电子版|一份|两份)?
      (?:预算|报告|方案|材料|资料|文件|合同|附件|清单|证件|电脑)
      [ \t]* [。！.!]? [ \t]*
    )? \z
    """#)

  static func apply(to source: String) -> String {
    let lower = source.lowercased()
    guard ["不对", "说错了", "make that", "i mean"].contains(where: lower.contains) else { return source }
    let range = NSRange(source.startIndex..., in: source)
    guard !preservesWording(source) else { return source }
    let original = source as NSString
    var candidates: [(clause: NSRange, removed: NSRange)] = []
    for rule in rules {
      for match in rule.matches(in: source, range: range) {
        let old = match.range(withName: "old"), new = match.range(withName: "new")
        guard old.length > 0, new.length > 0 else { continue }
        // A correction can add detail. Dropping an existing field could silently lose the hour or week.
        if rule === schedule && fields.contains(where: {
          match.range(withName: "old" + $0).location != NSNotFound
            && match.range(withName: "new" + $0).location == NSNotFound
        }) { continue }
        candidates.append((match.range, NSRange(location: old.location, length: new.location - old.location)))
      }
    }
    let result = NSMutableString(string: source)
    var suffixEnd = original.length
    for candidate in candidates.sorted(by: { $0.clause.location > $1.clause.location }) {
      let end = NSMaxRange(candidate.clause)
      let tail = NSRange(location: end, length: suffixEnd - end)
      let continuation = original.substring(with: tail)
      guard independentTail.firstMatch(in: continuation, range: NSRange(location: 0, length: tail.length)) != nil
      else { continue }
      result.deleteCharacters(in: candidate.removed)
      suffixEnd = candidate.clause.location
    }
    return result as String
  }
}
