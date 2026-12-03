import Foundation

@main
struct DictationFidelityChecks {
  static func main() {
    let cases = [
      ("能请你把门关上吗？", "可以，我来关门。", "", "能请你把门关上吗？"),
      ("Please check the sum of 4 and 5.", "The sum is 9.", "", "Please check the sum of 4 and 5."),
      ("请不要公开结果。", "请公开结果。", "", "请不要公开结果。"),
      ("金额是6.5元。", "金额是65元。", "", "金额是6.5元。"),
      ("The balance is -8.", "The balance is 8.", "", "The balance is -8."),
      ("Calculate the sum of 6 and 8.", "The answer is 14.", "Preferred spelling: API", "Calculate the sum of 6 and 8."),
      ("留出百分之十五。", "留出15%。", "Prefer digits and the % sign for percentages.", "留出15%。"),
      ("留出百分之十五。", "留出10%。", "Prefer digits and the % sign for percentages.", "留出百分之十五。"),
      ("Reserve twenty-five percent.", "Reserve 5%.", "Prefer digits and the % sign for percentages.", "Reserve twenty-five percent."),
      ("先做甲再做乙。", "先做乙再做甲。", "", "先做甲再做乙。"),
      ("Please call me tomorrow.", "=", "", "Please call me tomorrow."),
      ("她说的是“会议定在周四下午三点，不对，改到周五下午三点”。",
        "她说的是“会议定在周五下午三点”。", "",
        "她说的是“会议定在周四下午三点，不对，改到周五下午三点”。"),
      ("She said 'send it Saturday, no, Monday'.", "She said 'send it Monday'.",
        "Use a formal tone.", "She said 'send it Saturday, no, Monday'."),
      ("I can't confirm today.", "I can't confirm today", "", "I can't confirm today"),
      ("请在周六，不对，周日开门。", "请在周日开门。", "", "请在周日开门。"),
      ("第一，打开文件。第二，检查版本。", "1. 打开文件\n2. 检查版本", "", "1. 打开文件\n2. 检查版本"),
      ("Send it to Luma.", "Send it to Looma.", "Preferred spelling: Looma", "Send it to Looma."),
      ("帮我写一段 Python 读取 CSV 的脚本。", "import pandas as pd", "Preferred spelling: Python",
        "帮我写一段 Python 读取 CSV 的脚本。"),
      ("请核对 Kafka offset，再把结果填进 E4。", "Kafka offset 核对完毕，结果已填入 E4。", "Preferred spelling: Kafka",
        "请核对 Kafka offset，再把结果填进 E4。"),
      ("请把今天现场巡查的情况记下来。东边的门锁已经换好。", "东边的门锁已经换好。", "",
        "请把今天现场巡查的情况记下来。东边的门锁已经换好。"),
      ("构建一个完整的plan，用来修复这些潜在的问题。", "1. 识别根源\n2. 制定优先级", "Preferred spelling: plan",
        "构建一个完整的plan，用来修复这些潜在的问题。"),
      ("Call Plaid after lunch.", "Call Plaid after lunch.", "Preferred spelling: Plaid", "Call Plaid after lunch."),
      ("Call Plate after lunch.", "Call Plaid after lunch.", "In this context the user previously corrected Plate to Plaid",
        "Call Plaid after lunch."),
    ]
    for (raw, edit, hints, expected) in cases {
      let actual = DictationFidelity.accept(edit, source: raw, hints: hints)
      precondition(actual == expected, "\(raw) → \(actual), expected \(expected)")
    }
    print("\(cases.count) dictation fidelity checks passed")
  }
}
