import Foundation

// Run with: swiftc Sources/{Shortcut,VoiceSkills}.swift Verification/SkillCatalogChecks.swift -o /tmp/yuji-skill-check && /tmp/yuji-skill-check
@main struct SkillCatalogChecks {
  @MainActor static func main() async throws {
    let legacy = Data("""
      [{"id":"11111111-1111-1111-1111-111111111111",
        "name":"旧技能","instruction":"legacy instructions","phrases":["不再匹配的别名"],
        "shortcut":{"modifiers":[58],"key":13}}]
      """.utf8)
    let suite = "Yuji.SkillCatalogChecks.\(UUID())"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(legacy, forKey: "voiceSkills")
    let store = SkillStore(defaults: defaults)
    let old = store.skills[0]
    precondition(old.instruction == "legacy instructions")
    precondition(old.input == .text)
    precondition(old.shortcut == Shortcut(modifiers: [.leftOption], key: 13))
    precondition(SkillRoute.exact("不再匹配的别名", in: store.skills) == nil)

    let translation = VoiceSkill(name: "转为英文", instruction: "instructions must not enter the catalog")
    let mixedCase = VoiceSkill(name: "QA Report", instruction: "Write findings")
    store.save(translation)
    store.save(mixedCase)
    let restored = SkillStore(defaults: defaults).skills
    precondition(restored == [old, translation, mixedCase])
    for previous in ["finderPath", "pythonCopy", "imageCopy"] {
      var json = try JSONSerialization.jsonObject(with: legacy) as! [[String: Any]]
      json[0]["savedInput"] = previous
      if previous == "pythonCopy" { json[0]["pythonScript"] = "existing" }
      if previous == "imageCopy" { json[0]["imageScript"] = "jpeg(80)" }
      let migrated = try JSONDecoder().decode([VoiceSkill].self, from: JSONSerialization.data(withJSONObject: json))[0]
      precondition(migrated.input == .file && migrated.needsGeneration == (previous == "finderPath"))
      precondition(migrated.shortcut == old.shortcut)
    }

    precondition(defaults.data(forKey: "voiceSkills.v2.beforeMigration") == legacy)
    // Simulate an older client writing the entire legacy array after an unrelated edit.
    defaults.set(Data("[]".utf8), forKey: "voiceSkills")
    precondition(SkillStore(defaults: defaults).skills == restored)
    let corruptSuite = suite + ".corrupt"
    let corrupt = UserDefaults(suiteName: corruptSuite)!
    defer { corrupt.removePersistentDomain(forName: corruptSuite) }
    let bad = Data(("[" + String(decoding: legacy.dropFirst().dropLast(), as: UTF8.self) + ",{\"id\":\"oops\"}]").utf8)
    corrupt.set(bad, forKey: "voiceSkills")
    let recovered = SkillStore(defaults: corrupt)
    precondition(recovered.skills == [old] && recovered.storageNotice != nil)
    recovered.save(translation)
    precondition(SkillStore(defaults: corrupt).skills == [old, translation] && corrupt.data(forKey: "voiceSkills") == bad)
    let invalid = Data("broken".utf8)
    corrupt.set(invalid, forKey: "voiceSkills.v2")
    let blocked = SkillStore(defaults: corrupt)
    blocked.save(mixedCase)
    precondition(blocked.readOnly && corrupt.data(forKey: "voiceSkills.v2") == invalid)
    var photo = VoiceSkill(name: "图片处理", instruction: "压缩到 150 KB")
    photo.input = .file
    let catalog = [photo, translation]
    for context in [SkillCommand.Context.text, .speech] {
      let command = SkillCommand(context, in: catalog)
      precondition(command.skills == [translation] && command.recognitionTerms == ["转为英文"])
      precondition(SkillRoute.exact("图片处理", in: command.skills) == nil)
      precondition(SkillRoute.exact("转为英文", in: command.skills) == .skills([translation]))
    }
    let files = SkillCommand(.file, in: catalog)
    precondition(files.skills == [photo] && files.recognitionTerms == ["图片处理"])
    precondition(SkillRoute.exact("转为英文", in: files.skills) == nil)
    precondition(SkillRoute.exact("请用图片处理", in: files.skills) == .skills([photo]))
    precondition(SkillCommand(.text, in: [photo]).skills.isEmpty)
    precondition(SkillCommand(.file, in: [translation]).skills.isEmpty)
    print("PASS input type isolates vocabulary and exact skill matching before recognition")
    let code = "# output: jpg\ndef process(data):\n    return data"
    func waitForBuild() async throws {
      for _ in 0..<200 {
        if store.preparations[photo.id]?.failed != false { return }
        try await Task.sleep(for: .milliseconds(5))
      }
      fatalError("Skill build did not finish")
    }
    store.prepare(photo) { _ in code }
    precondition(store[photo.id] == nil && store.editorSkills.last == photo && store.isPreparing)
    let recoveredDraft = SkillStore(defaults: defaults)
    precondition(recoveredDraft.preparations[photo.id]?.draft == photo && recoveredDraft.preparations[photo.id]?.failed == true)
    precondition(recoveredDraft.unavailableReason(photo) != nil)
    try await waitForBuild()
    let ready = SkillStore(defaults: defaults)[photo.id]!
    precondition(ready.input == .file && ready.pythonScript == code && !ready.needsGeneration)
    precondition(SkillRoute.exact("图片处理", in: store.skills) == .skills([ready]))
    photo = ready
    photo.instruction = "压缩到 80 KB"
    precondition(photo.needsGeneration)
    precondition(store.unavailableReason(ready) == nil)
    store.prepare(photo) { _ in "late" }
    precondition(store.unavailableReason(ready) != nil && store.unavailableReason(photo) != nil)
    store.pause(photo.id)
    precondition(!store.isPreparing && store.unavailableReason(ready) != nil)
    store.discardPreparation(photo.id)
    precondition(store.unavailableReason(ready) == nil)
    store.prepare(photo, timeout: .milliseconds(30)) { _ in
      try? await Task.sleep(for: .seconds(1))
      return "timeout"
    }
    try await waitForBuild()
    precondition(store.preparations[photo.id]?.issue?.contains("超时") == true && store[photo.id] == ready)
    store.prepare(photo) { _ in throw CocoaError(.fileReadUnknown) }
    try await waitForBuild()
    precondition(store.preparations[photo.id]?.failed == true && store[photo.id] == ready)
    store.prepare(photo) { _ in
      try? await Task.sleep(for: .milliseconds(60))
      return "stale"
    }
    await Task.yield()
    store.prepare(photo) { _ in "new" }
    try await waitForBuild()
    try await Task.sleep(for: .milliseconds(90))
    precondition(store[photo.id]?.pythonScript == "new" && store.unavailableReason(ready) != nil)
    precondition(SkillStore(defaults: defaults).preparations.isEmpty)
    store.prepare(photo) { _ in "cancelled" }
    store.delete(photo.id)
    await Task.yield()
    precondition(store[photo.id] == nil && store.preparations.isEmpty)
    print("PASS background auto-save, retry, cancellation, legacy file inputs and no early activation")
    for input in ["转为英文", "请用「转为英文」！", "帮我用转为英文", "使用转为英文技能"] {
      precondition(SkillRoute.exact(input, in: restored) == .skills([translation]), input)
    }
    precondition(SkillRoute.exact("Run ＱＡ REPORT skill", in: restored) == .skills([mixedCase]))
    precondition(SkillRoute.exact("把标题改成转为英文", in: restored) == nil)
    precondition(SkillRoute.isLocalEdit("把标题改成转为英文"))
    precondition(SkillRoute.exact("调用不存在的技能", in: restored) == nil)

    let request = "把这段译成英文"
    let payload = try SkillRoute.catalogJSON(for: request, in: restored)
    let object = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as! [String: Any]
    let candidates = object["skills"] as! [[String: Any]]
    precondition(object["request"] as? String == request)
    precondition(candidates.count == restored.count)
    for (i, candidate) in candidates.enumerated() {
      precondition(Set(candidate.keys) == ["id", "name"])
      precondition(candidate["id"] as? Int == i + 1)
      precondition(candidate["name"] as? String == restored[i].name)
    }
    precondition(SkillRoute.classify("2", in: restored) == .skills([translation]))
    precondition(SkillRoute.classify("2,3", in: restored) == .skills([translation, mixedCase]))
    precondition(SkillRoute.classify("missing", in: restored) == .missing)
    for invalid in ["rewrite", "2,2", "4", "2,", "指令 2"] {
      precondition(SkillRoute.classify(invalid, in: restored) == .rewrite, invalid)
    }

    // Fn accepts semantic matches only for saved skills and verbatim input spans.
    precondition(SkillRoute.isReportedSpeech("她说需要翻成英语。"))
    precondition(!SkillRoute.isReportedSpeech("她说需要翻译，帮我把这段改成英文。"))
    precondition(SkillRoute.isGenericTranslation("请帮我翻译一下。"))
    precondition(SkillRoute.isGenericTranslation("Please translate this."))
    precondition(!SkillRoute.isGenericTranslation("翻译成英文"))
    let spoken = "把明天见翻成英语"
    let inline = SpokenSkill.parse("转为英文|明天见", utterance: spoken, skills: restored)
    precondition(inline == SpokenSkill(skill: translation, material: "明天见"))
    let reference = SpokenSkill(skill: translation, material: nil)
    for response in ["转为英文|-", "转为英文|刚才那段", "转为英文|the selected text"] {
      precondition(SpokenSkill.parse(response, utterance: "翻译刚才那段", skills: restored) == reference)
    }
    for response in ["0", "1", "未知技能|明天见", "转为英文|后天见", "转为英文|", "转为英文|" + spoken] {
      precondition(SpokenSkill.parse(response, utterance: spoken, skills: restored) == nil, response)
    }
    precondition(SpokenSkill.parse("转为英文|明天见", utterance: "把明天见翻成日语", skills: restored) == nil)
    precondition(SpokenSkill.parse("转为英文|-", utterance: "我要翻成英文，下午还要开会。", skills: restored) == nil)
    precondition(SpokenSkill.parse("转为英文|文档", utterance: "我要把文档翻成英文，下午还要开会。", skills: restored) == nil)
    precondition(SpokenSkill.parse("转为英文|hello", utterance: "translate hello into French", skills: restored) == nil)
    precondition(SpokenSkill.parse("转为英文|api", utterance: "把 API 翻成英文", skills: restored)?.material == "API")

    precondition(defaults.data(forKey: "voiceSkills") == Data("[]".utf8))
    print("PASS separate legacy store, salvage, read-only corruption, draft restore and paused shortcuts")
    let source = "提交到线上"
    let plain = "把选中文字翻译成英文"
    let leaked = #"{"input":"Submit to online"}"#
    precondition(SkillOutput.text(leaked, source: source, instruction: plain) == "Submit to online")
    precondition(SkillOutput.text("```json\n" + leaked + "\n```", source: source, instruction: plain) == "Submit to online")
    precondition(SkillOutput.text("```text\nA.\nB?\n```", source: source, instruction: plain) == "A.\nB?")
    precondition(SkillOutput.text("Submit to production.", source: source, instruction: plain) == "Submit to production.")
    precondition(SkillOutput.text(#"{"input":"A\nB"}"#, source: source, instruction: plain) == "A\nB")
    precondition(SkillOutput.text(leaked, source: leaked, instruction: plain) == leaked)
    for instruction in ["返回 JSON，只留 input 字段", "把文本转为 JSON", "Translate. Return valid JSON."] {
      precondition(SkillOutput.text(leaked, source: source, instruction: instruction) == leaked, instruction)
    }
    precondition(SkillOutput.text(leaked, source: source, instruction: "把选中文字翻译成英文，不要输出 JSON") == "Submit to online")
    let otherJSON = #"{"result":"ok","id":1}"#
    precondition(SkillOutput.text(otherJSON, source: source, instruction: plain) == otherJSON)
    print("Passed name routing, minimal catalog, edit fallback, and legacy storage checks")
  }
}
