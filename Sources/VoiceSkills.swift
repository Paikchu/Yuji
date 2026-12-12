import Foundation
import Combine

struct VoiceSkill: Codable, Equatable, Identifiable {
  enum Input: String, Codable { case text, file }

  var id = UUID()
  var name = ""
  var instruction = "" {
    didSet {
      if instruction != oldValue {
        imageScript = nil
        pythonScript = nil
      }
    }
  }
  var imageScript: String?
  var pythonScript: String?
  var shortcut: Shortcut?
  // Earlier versions stored three file modes. Never give a former path-only skill
  // access to contents until the user explicitly generates its file operation.
  private var savedInput: String?
  var input: Input {
    get {
      switch savedInput {
      case "finderPath", "imageCopy", "pythonCopy", "file": .file
      default: .text
      }
    }
    set {
      if newValue == .text {
        imageScript = nil
        pythonScript = nil
        savedInput = nil
      } else {
        savedInput = imageScript == nil ? "pythonCopy" : "imageCopy"
      }
    }
  }
  fileprivate var validEntry: Bool {
    let supported = savedInput == nil || ["text", "file", "finderPath", "imageCopy", "pythonCopy"].contains(savedInput)
    return supported && !SkillRoute.normalized(name).isEmpty && !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !(imageScript != nil && pythonScript != nil) && (savedInput != "finderPath" || pythonScript == nil && imageScript == nil)
  }
  var needsGeneration: Bool { input == .file && pythonScript == nil && imageScript == nil }

  // Preserve existing data and downgrade compatibility; never expose or route on it.
  private var phrases: [String]? = []

  init(name: String = "", instruction: String = "") {
    self.name = name
    self.instruction = instruction
  }
}

@MainActor final class SkillStore: ObservableObject {
  struct Preparation: Codable {
    let draft: VoiceSkill
    var token = UUID()
    var issue: String?
    var failed: Bool { issue != nil }
  }

  private struct Snapshot: Encodable {
    let skills: [VoiceSkill]
    let drafts: [Preparation]
  }

  @Published private(set) var skills: [VoiceSkill] = []
  @Published private(set) var preparations: [UUID: Preparation] = [:]
  @Published private(set) var storageNotice: String?
  private(set) var readOnly = false
  private var jobs: [UUID: Task<Void, Never>] = [:]
  var isPreparing: Bool { !jobs.isEmpty }
  var didFinishPreparing: (() -> Void)?
  private let defaults: UserDefaults
  private let key = "voiceSkills.v2"
  private let legacy = "voiceSkills"

  init(defaults: UserDefaults) {
    self.defaults = defaults
    let migrating = defaults.object(forKey: key) == nil
    let source = migrating ? legacy : key
    guard defaults.object(forKey: source) != nil else { return }
    guard let data = defaults.data(forKey: source),
      let object = try? JSONSerialization.jsonObject(with: data) else {
      damaged()
      return
    }
    let rows: [Any], drafts: [Any]
    if migrating, let entries = object as? [Any] {
      defaults.set(data, forKey: key + ".beforeMigration")
      rows = entries
      drafts = []
    } else if !migrating, let snapshot = object as? [String: Any],
      let entries = snapshot["skills"] as? [Any], let pending = snapshot["drafts"] as? [Any] {
      rows = entries
      drafts = pending
    } else {
      damaged()
      return
    }
    var skipped = 0
    func decode<T: Decodable>(_ row: Any, as type: T.Type) -> T? {
      guard JSONSerialization.isValidJSONObject(row),
        let bytes = try? JSONSerialization.data(withJSONObject: row)
      else { return nil }
      return try? JSONDecoder().decode(type, from: bytes)
    }
    var ids = Set<UUID>()
    for row in rows {
      guard let skill = decode(row, as: VoiceSkill.self), skill.validEntry, ids.insert(skill.id).inserted
      else { skipped += 1; continue }
      skills.append(skill)
    }
    for row in drafts {
      guard var item = decode(row, as: Preparation.self), item.draft.validEntry,
        item.draft.input == .file, preparations[item.draft.id] == nil
      else { skipped += 1; continue }
      if !item.failed { item.issue = "上次生成中断，要求已保留。请重新生成。" }
      preparations[item.draft.id] = item
    }
    if skipped > 0 {
      let backup = key + ".unreadable." + UUID().uuidString
      defaults.set(data, forKey: backup)
      storageNotice = "已备份并跳过 \(skipped) 条无法读取的技能记录。"
      defaults.set(storageNotice, forKey: key + ".warning")
    } else { storageNotice = defaults.string(forKey: key + ".warning") }
    if migrating || skipped > 0 { persist() }
  }

  private func damaged() {
    readOnly = true
    storageNotice = "技能库无法读取，已暂停写入并保留原数据。"
  }

  subscript(id: UUID) -> VoiceSkill? { skills.first { $0.id == id } }

  var editorSkills: [VoiceSkill] {
    skills.map { preparations[$0.id]?.draft ?? $0 } +
      preparations.values.compactMap { self[$0.draft.id] == nil ? $0.draft : nil }
        .sorted { $0.name < $1.name }
  }

  func nameInUse(_ name: String, excluding id: UUID? = nil) -> Bool {
    let key = SkillRoute.normalized(name)
    // A pending rename reserves both the current name and the draft name.
    return (skills + preparations.values.map(\.draft)).contains {
      $0.id != id && SkillRoute.normalized($0.name) == key
    }
  }

  func savedFileSkill(instruction: String, script: String, isPython: Bool) -> VoiceSkill? {
    skills.first {
      $0.input == .file && $0.instruction == instruction
        && (isPython ? $0.pythonScript : $0.imageScript) == script
    }
  }

  // Reuse the tested program verbatim. An edited instruction needs its own generation run.
  func addRecordedSkill(name: String, instruction: String, script: String, isPython: Bool) -> Bool {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !readOnly, !nameInUse(name), !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      savedFileSkill(instruction: instruction, script: script, isPython: isPython) == nil else { return false }
    var skill = VoiceSkill(name: name, instruction: instruction)
    if isPython { skill.pythonScript = script } else { skill.imageScript = script }
    skill.input = .file
    guard skill.validEntry else { return false }
    save(skill)
    return !readOnly && self[skill.id] == skill
  }

  // The editor can show a pending replacement. Block every invocation until it is resolved.
  func unavailableReason(_ skill: VoiceSkill) -> String? {
    if let item = preparations[skill.id] {
      return item.failed ? "功能尚未生效，请在「我的技能」中重试" : "功能正在生成，完成后再试"
    }
    guard let current = self[skill.id], current.name == skill.name,
      current.input == skill.input, current.instruction == skill.instruction,
      current.pythonScript == skill.pythonScript, current.imageScript == skill.imageScript
    else { return "技能已变化，请重新调用" }
    return current.needsGeneration ? "请在「我的技能」里编辑此技能并生成功能" : nil
  }

  // Leave 30 seconds beyond the script loop's 250-second deadline for the editor job.
  func prepare(_ draft: VoiceSkill, timeout: Duration = .seconds(280),
    using generate: @escaping (String) async throws -> String
  ) {
    guard !readOnly else { return }
    let id = draft.id
    jobs.removeValue(forKey: id)?.cancel()
    let preparation = Preparation(draft: draft)
    preparations[id] = preparation
    persist()
    jobs[id] = Task { [weak self] in
      let deadline = Task { [weak self] in
        do { try await Task.sleep(for: timeout) } catch { return }
        guard !Task.isCancelled, self?.preparations[id]?.token == preparation.token else { return }
        self?.pause(id, issue: "生成超时，要求已保留。请精简要求或稍后重试。")
      }
      defer {
        deadline.cancel()
        if !Task.isCancelled, let self {
          self.jobs[id] = nil
          self.didFinishPreparing?()
        }
      }
      do {
        try Task.checkCancellation()
        let code = try await generate(draft.instruction)
        guard let self, !Task.isCancelled else { return }
        var ready = draft
        ready.imageScript = nil
        ready.input = .file
        ready.pythonScript = code
        if let current = self[id] { ready.shortcut = current.shortcut }
        self.preparations[id] = nil
        self.save(ready)
      } catch {
        guard let self, !Task.isCancelled else { return }
        self.preparations[id]?.issue = error.localizedDescription
        self.persist()
      }
    }
  }

  func pause(_ id: UUID, issue: String = "已停止生成，要求已保留。") {
    guard let job = jobs.removeValue(forKey: id) else { return }
    job.cancel()
    preparations[id]?.issue = issue
    persist()
    didFinishPreparing?()
  }

  func discardPreparation(_ id: UUID) {
    guard !readOnly, preparations[id] != nil else { return }
    jobs.removeValue(forKey: id)?.cancel()
    preparations[id] = nil
    persist()
    didFinishPreparing?()
  }

  func save(_ skill: VoiceSkill) {
    guard !readOnly else { return }
    if let index = skills.firstIndex(where: { $0.id == skill.id }) { skills[index] = skill }
    else { skills.append(skill) }
    persist()
  }

  func delete(_ id: UUID) {
    guard !readOnly else { return }
    jobs.removeValue(forKey: id)?.cancel()
    preparations[id] = nil
    skills.removeAll { $0.id == id }
    persist()
    didFinishPreparing?()
  }

  private func persist() {
    let snapshot = Snapshot(skills: skills, drafts: Array(preparations.values))
    guard let data = try? JSONEncoder().encode(snapshot) else { damaged(); return }
    defaults.set(data, forKey: key)
  }
}

// Without a selection, a command may include its own material or start a second recording.
struct SpokenSkill: Equatable {
  let skill: VoiceSkill
  let material: String?

  // A reference selects the original text, never the words “this selection” themselves.
  private static let reference = try! NSRegularExpression(pattern: #"""
    (?ix)^\s*(?:
      (?:刚才|上面|前面|之前|选中|选定|所选|圈出)?的?(?:这|那|上|前)?(?:一)?(?:段|句|部分|段话|段文字|段内容|句话|篇文章|些文字|个文本|文字|选区|内容|文本)
      | (?:(?:this|that|the|my)\s+)?(?:selected\s+|highlighted\s+)?(?:text|selection|paragraph|sentence|passage)(?:\s+(?:in|into|to)\s+\w+)?
      | (?:这些|这段|这句话|这些内容)(?:变成|改成|翻成|译成|转成|翻译成)\p{Han}{1,5}
      | this|it
    )[。.!！?？,，\s]*$
    """#)

  private static let language = try! NSRegularExpression(pattern: #"""
    (?ix)(?:译成|翻成|转成|转为|译为|翻译为|翻译成|换成|用|改成|写成|翻译到|译到|^)
    \s*(英|中|汉|日|韩|法|德|西班牙|意大利|俄|葡萄牙|阿拉伯)(?:文|语)
    | \b(?:into|to|in)\s+(english|chinese|japanese|korean|french|german|spanish|italian|russian|portuguese|arabic)\b
    """#)

  private static func targetLanguage(_ text: String) -> String? {
    guard let match = language.matches(in: text, range: NSRange(text.startIndex..., in: text)).last else { return nil }
    if let range = Range(match.range(at: 1), in: text) {
      return ["英": "english", "中": "chinese", "汉": "chinese", "日": "japanese", "韩": "korean",
        "法": "french", "德": "german", "西班牙": "spanish", "意大利": "italian", "俄": "russian",
        "葡萄牙": "portuguese", "阿拉伯": "arabic"][String(text[range])]
    }
    return Range(match.range(at: 2), in: text).map { String(text[$0]).lowercased() }
  }

  static func parse(_ answer: String, utterance: String, skills: [VoiceSkill]) -> Self? {
    let fields = answer.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
    guard fields.count == 2, let skill = skills.first(where: {
      $0.name.caseInsensitiveCompare(fields[0].trimmingCharacters(in: .whitespaces)) == .orderedSame
    }) else { return nil }
    let body = fields[1].trimmingCharacters(in: .whitespacesAndNewlines)
    if let requested = targetLanguage(utterance), let offered = targetLanguage(skill.name),
      requested != offered { return nil }
    let separators = CharacterSet(charactersIn: "，,。！？!?；;\n")
    if body == "-" || reference.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)) != nil {
      // Don't discard a multi-clause dictation if the model lost the payload.
      let clauses = utterance.components(separatedBy: separators).filter { !SkillRoute.normalized($0).isEmpty }
      guard clauses.count <= 1 || clauses.contains(where: {
        reference.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil
      }) else { return nil }
      return Self(skill: skill, material: nil)
    }
    // Material must come from the microphone, never from text invented by the classifier.
    let options: String.CompareOptions = [.caseInsensitive, .widthInsensitive]
    let bare = body.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
    guard !bare.isEmpty, SkillRoute.normalized(body) != SkillRoute.normalized(utterance),
      let span = utterance.range(of: body, options: options) ?? utterance.range(of: bare, options: options)
    else { return nil }
    // If a whole sentence was silently dropped outside the material and the request,
    // preserve the dictation. This also avoids translating a lone noun from a story.
    let trim = separators.union(.whitespacesAndNewlines)
    let before = utterance[..<span.lowerBound].trimmingCharacters(in: trim)
    let after = utterance[span.upperBound...].trimmingCharacters(in: trim)
    guard ![before, after].contains(where: { $0.rangeOfCharacter(from: separators) != nil }) else { return nil }
    return Self(skill: skill, material: String(utterance[span]))
  }
}

enum SkillOutput {
  // Protect intentional structured output without requiring users to set a format.
  private static let explicitFormat = try! NSRegularExpression(pattern: #"""
    (?ix) (?: ^ | [。.!！?？,，;；:：] )
    [\s「“"]*
    (?: (?:请|直接|只|仅|最终|必须|严格|把结果|将结果|将其|把它|请将结果|请把结果)* \s*
          (?: (?:用|以) \s* (?:有效的?\s*)? (?:json|markdown) \s* (?:格式|输出|返回)
            | (?:输出|返回|生成|使用) \s* (?:有效的?\s*)? (?:json|markdown|代码块)
            | (?: (?:把|将) [^。.!！?？,，;；:：]{1,30}? )? (?:转成|转换成|转换为|转为|格式化为) \s* (?:json|markdown)
          )
      | (?: please\s+ )? (?: only\s+ )? (?: return|output|produce|format\s+as|use )
          \s+ (?: (?:only|valid|a)\s+ )* (?: json|markdown|code\s+block )
    )
    """#)

  static func text(_ draft: String, source: String, instruction: String) -> String {
    let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    if value == source.trimmingCharacters(in: .whitespacesAndNewlines) { return value }
    let instructionRange = NSRange(instruction.startIndex..., in: instruction)
    if explicitFormat.firstMatch(in: instruction, range: instructionRange) != nil { return value }

    var body = value
    let lines = body.components(separatedBy: .newlines)
    if lines.count > 2, let first = lines.first,
      ["```", "```text", "```plaintext", "```json"].contains(first.lowercased()),
      lines.last == "```", !lines.dropFirst().dropLast().contains(where: { $0.hasPrefix("```") })
    {
      body = lines.dropFirst().dropLast().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any],
      object.count == 1, let leaked = object["input"] as? String
    {
      return leaked.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return body
  }
}

/// Freeze the input and its vocabulary together, before speech recognition or name matching.
struct SkillCommand: Sendable {
  enum Context: Sendable { case speech, text, file }
  let context: Context
  let skills: [VoiceSkill]

  init(_ context: Context, in catalog: [VoiceSkill]) {
    self.context = context
    let input: VoiceSkill.Input = context == .file ? .file : .text
    skills = catalog.filter { $0.input == input }
  }

  var recognitionTerms: [String] { skills.prefix(12).map(\.name) }
}

enum SkillRoute: Equatable {
  case rewrite
  case missing
  case noFileAction
  case skills([VoiceSkill])
  case inline(VoiceSkill, String)

  static func normalized(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
      .split(whereSeparator: { $0.isWhitespace || $0.isPunctuation }).joined()
  }

  static func exact(_ request: String, in skills: [VoiceSkill]) -> Self? {
    let value = normalized(request)
    let prefixes = ["", "请", "用", "请用", "帮我用", "使用", "请使用", "帮我使用", "调用", "请调用", "运行", "执行",
      "启动", "打开", "用技能", "使用技能", "调用技能", "运行技能", "use", "run", "start"]
    let matches = skills.filter { skill in
      let name = normalized(skill.name)
      return !name.isEmpty && prefixes.contains { prefix in
        value == prefix + name || value == prefix + name + "技能"
          || value == prefix + name + "skill"
      }
    }
    return matches.isEmpty ? nil : .skills(matches)
  }

  // A single reported statement does not instruct Yuji. A following clause can
  // still supply a real command, e.g. “他说要翻译，帮我把这段改成英文”.
  static func isReportedSpeech(_ request: String) -> Bool {
    request.range(
      of: #"(?i)^\s*(?:[他她]们?说(?:过)?(?:想|要|需要)|(?:he|she|they) said (?:to|that)\b)[^，,。！？!?；;\n]+[。.!！?？]*\s*$"#,
      options: .regularExpression) != nil
  }

  // Asking for a translation alone does not choose a saved target language.
  // An exact name still wins if the user actually created a skill called “翻译”.
  static func isGenericTranslation(_ request: String) -> Bool {
    let value = normalized(request)
    return value.range(
      of: #"^(?:(?:请|帮我|麻烦你)*翻译(?:一下)?(?:这段话|这段文字|这句话)?|(?:please)?translate(?:this|it|thistext)?)$"#,
      options: .regularExpression) != nil
  }

  private static let localEdit = try! NSRegularExpression(pattern: #"""
    (?x) ^ (?:请|帮我)* (?:
      (?:把|将)? (?:第[一二三四五六七八九十0-9]+[句段行]|标题|小标题|开头|结尾|截止日期)
        (?:删掉|删除|去掉|换成|改成|改为|改到|修改为|替换成|替换为)
      | (?:删掉|删除|去掉) (?:第[一二三四五六七八九十0-9]+[句段行]|标题|小标题|开头|结尾)
      | (?:把|将) .{1,30} (?:缩短|精简|压缩) (?:到|至|为) [一二三四五六七八九十百千两0-9]
      | (?:把|将) 这(?:封|段|篇) .{0,10} 写得 (?:更|再)? (?:客气|礼貌|自然|口语|简洁|正式)
      | (?:change|set|rename|replace) (?:the|this)? (?:title|heading|subject)
        (?:to|with|as)
      | make (?:this|the) (?:email|text|paragraph|sentence) (?:more|less)
    )
    """#)

  // Spoken proofreading often says “解决语法错误” without using 改写/纠正.
  // Require an edit action, not a bare reference to grammar or a question about it.
  private static let grammarEdit = try! NSRegularExpression(pattern: #"""
    (?x) ^ (?:请你|请|帮我|麻烦你|麻烦|能不能|可不可以|可以|能)* (?:
      (?:解决|修复|修正|修|改|改掉|改好|纠正|更正|检查并修正) (?:一下)?
        (?:这(?:句话|句|段话|段文字|段|篇文章|篇)(?:里(?:面|边)?的?|中的?|的)?)?
        (?:语法(?:错误|问题)?|语病|病句|用词错误)
      | (?:把|将) (?:这(?:句话|句|段话|段文字|段|篇文章|篇)(?:里(?:面|边)?的?|中的?|的)?)?
        (?:语法(?:错误|问题)?|语病|病句|用词错误) (?:修一下|修好|修复|修正|改一下|改好|改掉|纠正|解决)
    ) (?:一下|吧|好吗|可以吗)? $
    """#)

  static func isLocalEdit(_ request: String) -> Bool {
    let value = normalized(request)
    let range = NSRange(value.startIndex..., in: value)
    return localEdit.firstMatch(in: value, range: range) != nil
      || grammarEdit.firstMatch(in: value, range: range) != nil
  }

  // Offer only the names during selection. Full instructions are used by runSkill after selection.
  static func catalogJSON(for request: String, in skills: [VoiceSkill]) throws -> String {
    struct Candidate: Encodable {
      let id: Int
      let name: String
    }
    struct Catalog: Encodable {
      let request: String
      let skills: [Candidate]
    }
    let candidates = skills.enumerated().map { Candidate(id: $0.offset + 1, name: $0.element.name) }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return String(decoding: try encoder.encode(Catalog(request: request, skills: candidates)), as: UTF8.self)
  }

  static func classify(_ response: String, in skills: [VoiceSkill]) -> Self {
    let answer = response.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if answer == "missing" { return .missing }
    let fields = answer.split(separator: ",", omittingEmptySubsequences: false)
    let numbers = fields.compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    guard !numbers.isEmpty, numbers.count <= 3, numbers.count == fields.count,
      Set(numbers).count == numbers.count, numbers.allSatisfy({ $0 > 0 && $0 <= skills.count })
    else { return .rewrite }
    return .skills(numbers.map { skills[$0 - 1] })
  }
}
