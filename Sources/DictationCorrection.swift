import Foundation

// Used only to distinguish quoted skill names from commands.
enum DictationCorrection {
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
}
