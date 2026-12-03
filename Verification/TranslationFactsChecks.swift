import Foundation

@main
struct TranslationFactsChecks {
  static func main() async throws {
    let english = TranslationFacts("Please schedule the architecture review for three o'clock on Friday and keep the budget at one hundred twenty thousand.")
    let chinese = TranslationFacts("我们把周三三点，不对，改到周三四点的评审先定下来，先别联系客户。")
    let good = "请将架构评审安排在周五三点，预算保持在十二万。"
    precondition(english.discrepancy(in: good) == nil)
    precondition(english.discrepancy(in: "请将架构评审安排在周五下午三点，预算保持在12万。") != nil)
    precondition(english.discrepancy(in: "请将架构评审安排在周五三点，预算保持在一百二十万。") != nil)
    precondition(chinese.sourceForTranslation == "我们把周三四点的评审先定下来，先别联系客户。")
    precondition(chinese.discrepancy(in: "Let's finalize the review for Wednesday at 4:00 and do not contact the client yet.") == nil)
    precondition(chinese.discrepancy(in: "Let's finalize the review at 4 PM on Thursday instead of Wednesday at 3 PM.") != nil)
    let two = TranslationFacts("我们周二下午三点评审，周四四点开会。")
    precondition(two.discrepancy(in: "We review at 3 PM on Tuesday and meet at four o’clock on Thursday.") == nil)
    precondition(two.discrepancy(in: "We review at 3 PM on Thursday and meet at four o’clock on Tuesday.") != nil)
    let literal = "她说：“周一三点，不对，改到周五四点。”"
    precondition(TranslationFacts(literal).sourceForTranslation == literal)
    let masked = english.protectedTranslation(target: "Simplified Chinese")
    precondition(masked.source.contains("for ZXFACT0QZ and keep the budget at ZXFACT1QZ."))
    let preserved = masked.restore("请安排在ZXFACT0QZ评审，预算为ZXFACT1QZ。")
    precondition(preserved == "请安排在周五3点评审，预算为12万。")
    precondition(masked.restore("ZXFACT0QZ ZXFACT0QZ ZXFACT1QZ") == nil)
    precondition(masked.restore("ZXFACT0QZ ZXFACT8QZ") == nil)
    precondition(english.discrepancy(in: "请在下午周五3点评审，预算为12万。") != nil)
    precondition(TranslationFacts("3:00 PM on Friday").discrepancy(in: "周五下午3点") == nil)
    precondition(TranslationFacts("3 in the afternoon").discrepancy(in: "下午3点") == nil)
    precondition(TranslationFacts("Thursday at four thirty").discrepancy(in: "周四4点半") == nil)
    precondition(TranslationFacts("Please call me at three.").discrepancy(in: "请三点给我电话。") == nil)
    precondition(TranslationFacts("There were four on Monday.").guidance(target: "English").contains("Monday."))
    precondition(TranslationFacts("The amount is $-45.").discrepancy(in: "金额为负45美元。") == nil)
    let conditional = "如果周二三点不合适，就改到周四五点。"
    precondition(TranslationFacts(conditional).sourceForTranslation == conditional)
    let budgetSource = "The marketing budget is $12,000 and the engineering budget is $20,000."
    let afternoon = TranslationFacts("我下午回复。")
    precondition(afternoon.discrepancy(in: "I'll reply in the afternoon.") == nil)
    precondition(afternoon.discrepancy(in: "I'll reply in the morning.") != nil)
    precondition(TranslationFacts("我准备好了。").discrepancy(in: "I am ready.") == nil)
    let costs = TranslationFacts(budgetSource)
    precondition(costs.hasMultipleAssignments)
    precondition(costs.discrepancy(in: "市场预算1.2万美元，工程预算2万美元。") == nil)
    precondition(costs.discrepancy(in: "市场预算2万美元，工程预算1.2万美元。") != nil)
    precondition(costs.discrepancy(in: "市场预算1.2万欧元，工程预算2万美元。") != nil)
    precondition(TranslationFacts("成本为一点五万元。").discrepancy(in: "The cost is 15,000 yuan.") == nil)
    precondition(TranslationFacts("有一点担心，我们的重点是评审。").guidance(target: "English").isEmpty)
    precondition(TranslationFacts("The amount is minus 120 thousand dollars.").discrepancy(in: "金额为12万美元。") != nil)
    precondition(TranslationFacts("The amount is 120 thousand yen.").discrepancy(in: "金额为12万日元。") == nil)
    precondition(TranslationFacts("Budget ¥12000.").discrepancy(in: "预算12000元") != nil)
    precondition(TranslationFacts("No date has been set.").discrepancy(in: "周三三点。") != nil)
    var generated = 0
    var bindings = 0
    let rejected = try await costs.verifiedTranslation(verifyBindings: { _ in bindings += 1; return false }) { _, reason in
      generated += 1
      precondition((generated == 1) == (reason == nil))
      return "工程预算1.2万美元，市场预算2万美元。"
    }
    precondition(rejected == .original(budgetSource) && generated == 2 && bindings == 2)
    for answer in [good, "评审在周一下午四点"] {
      var calls = 0
      let actual = try await english.verifiedTranslation { _, reason in
        calls += 1
        precondition((calls == 1) == (reason == nil))
        return calls == 1 ? "评审在周一下午四点" : answer
      }
      precondition(calls == 2 && actual == (answer == good ? .translated(good) : .original("Please schedule the architecture review for three o'clock on Friday and keep the budget at one hundred twenty thousand.")))
    }
    let price = TranslationFacts("每份三点五元。")
    precondition(price.discrepancy(in: "Each serving costs 3.50 yuan.") == nil)
    precondition(price.discrepancy(in: "Each serving is at 3:05.") != nil)
    let cents = TranslationFacts("The price is twenty dollars and fifty cents.")
    precondition(cents.discrepancy(in: "价格是20.50美元。") == nil)
    precondition(cents.discrepancy(in: "价格是20美元。") != nil)
    let evening = TranslationFacts("周五晚上再谈。")
    precondition(evening.discrepancy(in: "Let's discuss this on Friday evening.") == nil)
    precondition(evening.discrepancy(in: "Let's discuss this on Friday afternoon.") != nil)
    precondition(evening.protectedTranslation(target: "English").restore("Discuss on ZXFACT0QZ.") == "Discuss on Friday evening.")
    let backup = "周三三点，不对，改到周三四点。原来的时间留作备选。"
    let scheduleWithBackup = TranslationFacts(backup)
    precondition(scheduleWithBackup.sourceForTranslation == backup)
    precondition(scheduleWithBackup.discrepancy(in: "Move the review from Wednesday at 3:00 to Wednesday at 4:00. Keep the original time as a backup.") == nil)
    precondition(scheduleWithBackup.discrepancy(in: "Set the review for Wednesday at 4:00. Keep the original time as a backup.") != nil)
    let afterCorrection = try await chinese.verifiedTranslation { _, _ in "The review is on Tuesday at 5 PM." }
    precondition(afterCorrection == .original("我们把周三三点，不对，改到周三四点的评审先定下来，先别联系客户。"))
    print("Translation fact checks passed")
  }
}
