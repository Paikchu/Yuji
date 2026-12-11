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
  var needsGeneration: Bool { input == .file && pythonScript == nil && imageScript == nil }

  // Preserve existing data and downgrade compatibility; never expose or route on it.
  private var phrases: [String]? = []

  init(name: String = "", instruction: String = "") {
    self.name = name
    self.instruction = instruction
  }
}

@MainActor final class SkillStore: ObservableObject {
  @Published private(set) var skills: [VoiceSkill]
  struct Preparation {
    let draft: VoiceSkill
    var failed = false
  }
  @Published private(set) var preparations: [UUID: Preparation] = [:]
  private var jobs: [UUID: Task<Void, Never>] = [:]
  private let defaults: UserDefaults
  private let key = "voiceSkills"

  init(defaults: UserDefaults) {
    self.defaults = defaults
    skills = defaults.data(forKey: key).flatMap {
      try? JSONDecoder().decode([VoiceSkill].self, from: $0)
    } ?? []
  }

  subscript(id: UUID) -> VoiceSkill? { skills.first { $0.id == id } }

  // Unfinished drafts stay out of the active shortcut and voice catalogs.
  var editorSkills: [VoiceSkill] {
    skills.map { preparations[$0.id]?.draft ?? $0 } +
      preparations.values.compactMap { self[$0.draft.id] == nil ? $0.draft : nil }
  }

  func prepare(_ draft: VoiceSkill, using generate: @escaping (String) async throws -> String) {
    let id = draft.id
    discardPreparation(id)
    preparations[id] = Preparation(draft: draft)
    jobs[id] = Task { [weak self] in
      do {
        try Task.checkCancellation()
        let code = try await generate(draft.instruction)
        guard let self, !Task.isCancelled else { return }
        var ready = draft
        ready.input = .file
        ready.pythonScript = code
        ready.imageScript = nil
        if let current = self[id] { ready.shortcut = current.shortcut }
        self.save(ready)
        self.jobs[id] = nil
        self.preparations[id] = nil
      } catch {
        guard let self, !Task.isCancelled else { return }
        self.jobs[id] = nil
        self.preparations[id]?.failed = true
      }
    }
  }

  func discardPreparation(_ id: UUID) {
    jobs.removeValue(forKey: id)?.cancel()
    preparations[id] = nil
  }

  func save(_ skill: VoiceSkill) {
    var next = skills
    if let index = next.firstIndex(where: { $0.id == skill.id }) {
      next[index] = skill
    } else {
      next.append(skill)
    }
    update(next)
  }

  func delete(_ id: UUID) {
    discardPreparation(id)
    update(skills.filter { $0.id != id })
  }

  private func update(_ next: [VoiceSkill]) {
    defaults.set(try! JSONEncoder().encode(next), forKey: key)
    skills = next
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

enum SkillRoute: Equatable {
  case rewrite
  case missing
  case skills([VoiceSkill])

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
