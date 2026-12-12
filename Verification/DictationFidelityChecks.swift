import Foundation

@main
struct DictationFidelityChecks {
  static func main() {
    let cases = [
      ("把圆盘顺时针转半圈。上一句把方向颠倒了，按逆时针拧。", "把圆盘逆时针拧半圈。", "", "把圆盘逆时针拧半圈。"),
      ("外面那盏，那个外面那盏外面那盏小灯还亮着。", "外面那盏小灯还亮着。", "", "外面那盏小灯还亮着。"),
      ("你能把这个问题帮我解决一下吗？", "能帮我解决一下这个问题吗？", "", "能帮我解决一下这个问题吗？"),
      ("明天办两件事，一是取件，二是还书。", "明天办两件事：\n1. 取件\n2. 还书", "", "明天办两件事：\n1. 取件\n2. 还书"),
      ("明天给张总回电话下午三点。", "明天下午三点给张总回电话。", "", "明天下午三点给张总回电话。"),
      ("我们，我们得去楼顶量一量。", "我们得去楼顶量一量。", "", "我们得去楼顶量一量。"),
      ("今日预算是6.5元。", "今日预算是65元。", "", "今日预算是6.5元。"),
      ("Nobody agreed.", "=nobody agreed", "", "Nobody agreed."),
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
      ("I think, uh, I think we should send it.", "I think we should send it.", "",
        "I think we should send it."),
      ("Send it on Monday. Sorry, make that Friday.", "Send it on Friday.", "", "Send it on Friday."),
      ("嗯，今天这会议改到明天下午四点啊，不对，改到明天下午五点。先别加其他议题。",
        "嗯，今天这会议改到明天下午五点。先别加其他议题。", "",
        "嗯，今天这会议改到明天下午五点。先别加其他议题。"),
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
    let keep = [
      ("我们明天下午3点开会，不对，4点。", "我们明天下午5点开会。"),
      ("今天发给王总，明早确认。", "今天发给李总，明早确认。"),
      ("出发前记得带上 5 公斤的行李。", "出发前记得带上 5 公里的行李。"),
      ("这块布怎么固定？用 velcro。", "这块布用 velcro 固定。"),
      ("The 梧桐树 blocks the last strip of sun.", "The wutong tree blocks the last strip of sun."),
      ("请跟进这两个价格。\n1.5 元\n2.5 元", "请跟进这两个价格。\n3.5 元\n4.5 元"),
      ("还原现场录音，对方说了三声：“走，走，走。”", "“走，走，走。”"),
      ("请把合同发给王总，附件只给财务。", "请把合同发给财务。"),
      ("Ship the samples only after payment.", "Ship the samples."),
      ("Ship only after payment. Sorry for the delay.", "for the delay."),
      ("Send it on Monday. Sorry, make that Friday.", "Friday."),
      ("Keep both versions in the transcript. Send it Monday. Sorry, make that Friday.",
        "Keep both versions in the transcript. Send it Friday."),
      ("请把两个版本都记下来，周一交稿。不对，周五交稿。", "请把两个版本都记下来，周五交稿。"),
    ]
    for (raw, edit) in keep {
      precondition(DictationFidelity.accept(edit, source: raw, hints: "") == raw, raw)
    }
    let bothDates = "请把两个版本都记下来，周一交稿。不对，周五交稿。"
    precondition(DictationCorrection.apply(to: bothDates) == bothDates)
    for (raw, edit, hints, expected) in cases {
      let actual = DictationFidelity.accept(edit, source: raw, hints: hints)
      precondition(actual == expected, "\(raw) → \(actual), expected \(expected)")
    }
    print("\(cases.count + keep.count) dictation fidelity checks passed")
  }
}
