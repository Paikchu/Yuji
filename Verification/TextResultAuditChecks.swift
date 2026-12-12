// Standalone text audit checks. No script interpreter or model is used.
import Foundation

struct VoiceError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

@main struct TextResultAuditChecks {
  static func main() throws {
    func audit(_ request: String, _ sources: [String], _ output: String, format: PythonScript.Format = .txt) throws -> [String] {
      // Nonzero data indices exercise the slices from the real length-prefixed batch.
      let inputs = sources.map { Data(("1234" + $0).utf8).dropFirst(4) }
      return try TextResultAudit.verify(instruction: request, format: format, inputs: inputs, output: output)
    }
    func accepts(_ request: String, _ sources: [String], _ output: String, format: PythonScript.Format = .txt) throws {
      let checks = try audit(request, sources, output, format: format)
      precondition(!checks.isEmpty, "Unrecognized task \(request)")
    }
    func rejects(_ request: String, _ sources: [String], _ output: String) throws {
      do {
        _ = try audit(request, sources, output)
        fatalError("Wrong result accepted for \(request)")
      } catch let failure as FileAuditFailure {
        precondition(!failure.localizedDescription.contains("private-42"))
      }
    }

    let upper = "把每份文本中的英文字母转成大写，保留其他字符，输出 TXT。"
    try accepts(upper, ["\u{FEFF}aß 世界\r\nfoo"], "Aß 世界\nFOO")
    try rejects(upper, ["aß"], "ASS")
    let spoken = "把每一份文本里面的英文字母都转成大写，保留其他字符，输出txt文件。"
    try accepts(spoken, ["文件二 New"], "文件二 NEW")
    try rejects(spoken, ["文件二 New"], "文件二 New")
    try accepts("将文本逐个转为大写，输出 TXT", ["ALREADY"], "ALREADY")
    try rejects("将文本逐个转为大写，输出 TXT", ["private-42"], "private-42")
    try accepts("转大写", ["straße"], "STRASSE")
    try accepts("lowercase the text", ["A! 中文"], "a! 中文", format: .md)
    try rejects("把这些文件都改成小写", ["ABC!"], "abc")
    print("PASS case conversion, BOM and newline handling, unchanged compliant input")

    let dedup = "把 UTF-8 文本按行处理，去掉首尾空格和空白行，忽略大小写去重，保留第一次出现的拼写和原顺序。输出 TXT，每行一项。"
    let names = [" Bob \n张三\n\nbob\n张三\n ALICE \nalice"]
    try accepts(dedup, names, "Bob\n张三\nALICE")
    try rejects(dedup, names, "bob\n张三\nALICE")
    try rejects(dedup, names, "Bob\n张三\nALICE\nalice")
    let firstSeen = "将 UTF-8 名单逐行去重，保留第一次出现的顺序，输出 TXT"
    try accepts(firstSeen, ["李四\r\n张三\r\n李四"], "李四\n张三")
    try rejects(firstSeen, ["李四\r\n张三\r\n李四"], "张三\n李四")
    try accepts("去重", ["alice\nBob\nalice"], "alice,Bob")
    try accepts("按行去重", ["a\nb\na\n"], "a\nb\n")
    try rejects("按行去重", ["a\nb\na"], "a")
    try rejects("删除重复行", ["a\nb\na"], "a\nb\na")
    try accepts("去掉空白行", ["\n a \n\t \nb\n"], " a \nb")
    try rejects("去掉空白行", ["\n a \n\t \nb\n"], "a\nb")
    try rejects("去空行", ["a\n\nb"], "a\n\nb")
    print("PASS deduplication, first spelling and nonempty line preservation")

    let merge = "将选中的多个 TXT 文件按顺序合并成一个 TXT 文件，每份之间用一个换行符分隔，末尾不加换行。"
    let files = ["第一份", "B", "第三份"]
    try accepts("按顺序合并文本", ["a\n", "b\n"], "a\nb")
    try accepts(merge, files, "第一份\nB\n第三份")
    try rejects(merge, files, "第一份\n第三份")
    try rejects(merge, files, "B\n第一份\n第三份")
    try rejects(merge, files, "第一份\nB\n第三份\n")
    try rejects(merge, files, "第一份B第三份")
    let lines = "把这些 TXT 文件按顺序合并成一份 TXT，每份之间换行"
    try accepts(lines, ["第一份\r\n", "B", "第三份"], "第一份\nB\n第三份\n")
    try rejects(lines, files, "第一份B第三份")
    try accepts("按顺序合并文本，输出 TXT", ["中文 beta", "!alpha-431"], "中文 beta|!alpha-431")
    try accepts("把这几个TXT文件合并成一个TXT文件", ["first", "last"], "first\nlast")
    try rejects("merge text files in order", ["same", "same"], "same")
    try rejects("按顺序拼接文本", ["a", "b"], "a\nextra\nb")
    print("PASS all real inputs, order, multiplicity and requested separators")

    for request in ["不要转大写", "仅首字母大写", "转大写并翻译成英文", "只把第二行转为小写", "金额转大写",
                    "去重后排序", "按姓名去重", "不要删除空行", "do not uppercase the text"] {
      let checks = try audit(request, ["Hello\nHello"], "Something else")
      precondition(checks.isEmpty, "Inferred an ambiguous task \(request)")
    }
    let combined = try audit("合并并总结这些文件", files, "Summary")
    let csv = try audit("转大写", ["hello"], "hello", format: .csv)
    let invalid = try TextResultAudit.verify(instruction: "转大写", format: .txt, inputs: [Data([0xff])], output: "unknown")
    let many = try audit("按行去重", [String(repeating: "a\n", count: 100_001)], "b")
    precondition(combined.isEmpty && csv.isEmpty && invalid.isEmpty && many.isEmpty)
    print("PASS no claim for negation, ambiguous operations, non-text and over-budget data")
  }
}
