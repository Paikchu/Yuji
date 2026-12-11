import Foundation

// Run with: swiftc Sources/{Shortcut,VoiceSkills}.swift Verification/SkillCatalogChecks.swift -o /tmp/yuji-skill-check && /tmp/yuji-skill-check
@main struct SkillCatalogChecks {
  @MainActor static func main() throws {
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
    var pathSkill = old
    pathSkill.input = .finderPath
    store.save(pathSkill)
    precondition(SkillStore(defaults: defaults).skills == [pathSkill, translation, mixedCase])
    pathSkill.input = .text
    store.save(pathSkill)
    precondition(SkillStore(defaults: defaults).skills == restored)
    var photo = VoiceSkill.imageExample
    precondition(photo.input == .pythonCopy && photo.processesCopy)
    photo.pythonScript = "# output: jpg\ndef process(data):\n    return data"
    store.save(photo)
    let reloaded = SkillStore(defaults: defaults).skills
    precondition(reloaded == restored + [photo])
    precondition(SkillRoute.exact("图片处理", in: reloaded) == .skills([photo]))
    photo.instruction = "压缩到 80 KB"
    precondition(photo.pythonScript == nil)
    photo.pythonScript = "# output: txt\ndef process(data):\n    return data"
    photo.input = .finderPath
    precondition(photo.pythonScript == nil && !photo.processesCopy)
    photo.input = .imageCopy
    photo.imageScript = "jpeg(80)"
    store.save(photo)
    precondition(SkillStore(defaults: defaults)[photo.id]?.imageScript == "jpeg(80)")
    store.delete(photo.id)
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

    struct LegacyReader: Decodable { let phrases: [String] }
    let rollback = try JSONDecoder().decode([LegacyReader].self, from: defaults.data(forKey: "voiceSkills")!)
    precondition(rollback.map(\.phrases) == [["不再匹配的别名"], [], []])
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
