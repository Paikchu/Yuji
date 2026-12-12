import Foundation

/// Only the description and validation feedback reach the model. File bytes stay in the sandbox path.
enum FileScriptLoop {
  typealias Generate = @Sendable (_ feedback: String) async throws -> String
  typealias Attempt = @MainActor @Sendable (_ number: Int, _ limit: Int) -> Void
  static let limit = 5
  // One shared deadline across generation, validation and repair. A slower round may borrow time.
  static let timeLimit: Duration = .seconds(limit * 50)

  static func separateOutputs(_ request: String) -> Bool {
    request.range(of: #"(?i)逐个|逐份|分别|各自|独立(?:保存|输出|处理)|每(?:一)?(?:个|份)文件内|(?:不要|不用|不需(?:要)?|不|别)(?:再)?(?:合并|拼接)|\b(?:individually|separately|one by one|each file|do not merge)\b"#,
      options: .regularExpression) != nil
  }

  static func combines(_ request: String) -> Bool {
    guard !separateOutputs(request) else { return false }
    return request.range(of: #"(?i)合并(?!重复行|单元格)|拼接|拼成|汇总到|汇总成|合成一|(?:拼|合成)(?:为|成)?(?:一张|一个)?长图|整合成|合为一|合在一起|拼在一起|并成一|组合成|\b(?:merge|combine|concatenate|stitch)\b|join\s+(?:the|these|all)\b"#,
      options: .regularExpression) != nil
  }

  struct Verified: Sendable {
    let script: PythonScript
    let output: AuditedFile?
    let repairedAudit: Bool
    let repairedDraft: Bool
  }

  /// Bound the caller's wait even if an inference backend does not cooperate with cancellation.
  /// The worker may validate copies, but it cannot publish files or save a skill.
  static func prepare(instruction: String, many: Bool, timeout: Duration = timeLimit,
    attempt: @escaping Attempt = { _, _ in }, generate: @escaping Generate,
    trial: @escaping @Sendable (PythonScript) async throws -> AuditedFile? = { _ in nil }
  ) async throws -> Verified {
    try Task.checkCancellation()
    _ = try FileRequirements(instruction)
    let (stream, continuation) = AsyncStream<Result<Verified, Error>>.makeStream(bufferingPolicy: .bufferingOldest(1))
    let worker = Task {
      do {
        let value = try await verify(instruction: instruction, many: many, attempt: attempt,
                                     generate: generate, trial: trial)
        continuation.yield(.success(value))
      } catch { continuation.yield(.failure(error)) }
    }
    let timer = Task {
      do { try await Task.sleep(for: timeout) } catch { return }
      continuation.yield(.failure(VoiceError("生成脚本超时，已停止。请简化要求后重试。")))
    }
    defer { worker.cancel(); timer.cancel(); continuation.finish() }
    for await result in stream {
      try Task.checkCancellation()
      return try result.get()
    }
    throw CancellationError()
  }

  private static func verify(instruction: String, many: Bool, attempt: Attempt, generate: Generate,
    trial: @Sendable (PythonScript) async throws -> AuditedFile?
  ) async throws -> Verified {
    var feedback = ""
    var failures: [String: Error] = [:]
    for round in 1...limit {
      try Task.checkCancellation()
      await attempt(round, limit)
      let draft = try await generate(feedback).trimmingCharacters(in: .whitespacesAndNewlines)
      try Task.checkCancellation()
      guard draft != "UNSUPPORTED" else { throw VoiceError("暂不支持这个文件操作，未生成脚本") }
      if let previous = failures[draft] {
        if let failure = previous as? FileAuditFailure { throw FileAuditFailure(failure.reason + "。脚本重复，已停止") }
        throw VoiceError("脚本重复，已停止。\(previous.localizedDescription)")
      }
      var code = draft
      var stage = "source validation"
      do {
        let candidate = try PythonScript(draft, instruction: instruction)
        guard candidate.combinesFiles == many else {
          throw VoiceError(many ? "合并文件需要 def process_many(files)" : "逐个处理需要 def process(data)")
        }
        let script = try await candidate.repairingDraft()
        code = script.code
        stage = "sandbox preflight"
        try await script.preflight(requireProgress: true)
        try Task.checkCancellation()
        stage = "real input and output audit"
        return Verified(script: script, output: try await trial(script),
                        repairedAudit: failures.values.contains { $0 is FileAuditFailure },
                        repairedDraft: code != candidate.code || round > 1)
      } catch is CancellationError { throw CancellationError() }
      catch let empty as EmptyFileResult { throw empty }
      catch let limit as ScriptResourceLimit { throw limit }
      catch let issue as ScriptPackageIssue { throw issue }
      catch {
        try Task.checkCancellation()
        // System I/O errors may include a private path and cannot be fixed by rewriting Python.
        guard error is VoiceError || error is FileAuditFailure || error is ScriptDiagnostic else { throw error }
        let issue = error.localizedDescription
        failures[draft] = error
        guard round < limit, PythonSandbox.available else {
          if let failure = error as? FileAuditFailure {
            throw FileAuditFailure("第\(round)轮，\(failure.reason)")
          }
          throw VoiceError("脚本验证未通过（第\(round)轮）\(issue)")
        }
        let detail = (error as? ScriptDiagnostic)?.feedback(source: code) ?? String(issue.prefix(300))
        feedback = """

          Attempt \(round) failed during \(stage). Fix this error and return the COMPLETE corrected program.
          \(detail)
          Keep working parts. Never hide exceptions or return a placeholder. Do not repeat the failed program.
          Previous attempt:
          \(code.prefix(5000))
          """
      }
    }
    throw VoiceError("脚本验证未通过，已停止")
  }
}

enum FileProgram: Sendable {
  case python(PythonScript)
  case image(ImageScript)

  var code: String {
    switch self {
    case .python(let script): script.code
    case .image(let script): script.code
    }
  }
  var isPython: Bool { if case .python = self { true } else { false } }
  var combinesFiles: Bool { if case .python(let script) = self { script.combinesFiles } else { false } }
}

struct FileBatchResult {
  var program: FileProgram?
  var outputs: [SkillFile.Result] = []
  var failures: [String] = []
  var emptyCount = 0
  var cancelled = false
  var stopped: String?
  private(set) var auditChecks: [String: Int] = [:]
  var auditFailures = 0
  var repairedAudit = false
  var repairedDraft = false
  let total: Int
  let combined: Bool

  var successful: Bool { !outputs.isEmpty && failures.isEmpty && stopped == nil && !cancelled }
  var canSaveSkill: Bool { !outputs.isEmpty && auditFailures == 0 }

  mutating func record(_ output: SkillFile.Result, checks: [String]) {
    outputs.append(output)
    for check in Set(checks) { auditChecks[check, default: 0] += 1 }
  }

  var auditSummary: String? {
    var lines: [String] = []
    if !outputs.isEmpty {
      let items = auditChecks.keys.sorted().map { key in
        let count = auditChecks[key] ?? 0
        return count == outputs.count ? key : "\(key)（\(count) 份）"
      }
      lines.append("已检查 \(outputs.count) 份结果的格式和可读性。")
      if items.isEmpty { lines.append("仅做了基础检查，未核对具体内容。") }
      else { lines.append("还核对了" + items.joined(separator: "、") + "。") }
      if repairedAudit { lines.append("发现问题后已自动修正脚本并重新核对。") }
      else if repairedDraft { lines.append("脚本已自动修正并通过验证。") }
    }
    if auditFailures > 0 { lines.append("\(auditFailures) 份结果未通过审计，未保存。") }
    return lines.isEmpty ? nil : lines.joined(separator: "\n")
  }
  var summary: String {
    if let stopped { return stopped }
    let prefix = cancelled ? "已取消，" : ""
    if combined && successful { return "已将 \(total) 个文件合并为 1 个文件" }
    if (total == 1 || combined) && !cancelled, let failure = failures.first { return failure }
    return "\(prefix)已保存 \(outputs.count) 个，失败 \(failures.count) 个"
  }
  var historySummary: String {
    var lines = ["选中 \(total) 个文件", summary]
    if total > 1 && !combined { lines.append(contentsOf: failures) }
    return lines.joined(separator: "\n")
  }
}

enum FileBatch {
  typealias Begin = @MainActor @Sendable (_ input: String, _ index: Int, _ total: Int) -> Void

  @concurrent static func snapshot(_ paths: [String]) async -> [SkillFile] {
    var files: [SkillFile] = []
    files.reserveCapacity(paths.count)
    for path in paths {
      guard !Task.isCancelled else { return [] }
      files.append(SkillFile(path: path))
    }
    return files
  }

  static func inputTypes(_ files: [SkillFile]) -> String {
    let supported: Set<String> = ["pdf", "docx", "xlsx", "xls", "pptx", "png", "jpeg", "jpg", "webp", "heic", "heif", "csv", "txt", "md", "json"]
    return Set(files.lazy.map { $0.url.pathExtension.lowercased() }.filter(supported.contains))
      .sorted().joined(separator: ", ")
  }

  static func run(files: [SkillFile], instruction: String, existing: FileProgram?,
    generate: @escaping FileScriptLoop.Generate, attempt: @escaping FileScriptLoop.Attempt = { _, _ in },
    begin: @escaping Begin = { _, _, _ in }, progress: @escaping SkillFile.Progress = { _ in }
  ) async -> FileBatchResult {
    let many = existing?.combinesFiles ?? FileScriptLoop.combines(instruction)
    var result = FileBatchResult(program: existing, total: files.count, combined: many)
    guard !files.isEmpty, !many || files.count > 1 else {
      result.stopped = many ? "合并操作需要至少两个文件" : "请先在 Finder 中选中文件"
      return result
    }
    // Independent files share a single validated program. Only open one input at a time.
    let tasks = many ? 1 : files.count
    do {
      if existing == nil && tasks > 1 {
        let verified = try await FileScriptLoop.prepare(instruction: instruction, many: false,
          attempt: attempt, generate: generate)
        result.program = .python(verified.script)
        result.repairedAudit = verified.repairedAudit
        result.repairedDraft = verified.repairedDraft
      }
      for index in 0..<tasks {
        try Task.checkCancellation()
        let file = files[index]
        let input = many ? "合并 \(files.count) 个文件" : file.url.lastPathComponent
        await begin(input, index + 1, tasks)
        do {
          var checks: [String] = []
          let output = try await file.exportCopy(progress: progress) { copy in
            let audited: AuditedFile
            let suffix: String
            switch result.program {
            case .image(let script):
              audited = try await FileResultAudit.legacyImage(script, instruction: instruction, copy: copy, progress: progress)
              suffix = "jpg"
            case .python(let script):
              audited = try await transform(script, copy: copy, files: files, progress: progress)
              suffix = script.format.rawValue
            case nil:
              // Keep the exact audited bytes within the original generation budget. Never execute twice to save.
              let verified = try await FileScriptLoop.prepare(instruction: instruction, many: many,
                attempt: attempt, generate: generate) { script in
                await begin(input, 1, 1)
                return try await transform(script, copy: copy, files: files, progress: progress)
              }
              guard let value = verified.output else { throw VoiceError("未收到验证结果") }
              result.program = .python(verified.script)
              result.repairedAudit = verified.repairedAudit
              result.repairedDraft = verified.repairedDraft
              audited = value
              suffix = verified.script.format.rawValue
            }
            checks = audited.checks
            return (suffix, audited.data)
          }
          result.record(output, checks: checks)
        } catch is CancellationError { throw CancellationError() }
        catch {
          if error is FileAuditFailure { result.auditFailures += 1 }
          if error is EmptyFileResult { result.emptyCount += 1 }
          let label = tasks > 1 ? file.url.lastPathComponent + " · " : ""
          result.failures.append(label + error.localizedDescription)
          if error is ScriptPackageIssue { result.stopped = error.localizedDescription; break }
          if error is ScriptResourceLimit && tasks > 1 {
            result.stopped = "任务超时或资源不足，已停止。已保存 \(result.outputs.count) 个"
            break
          }
          if tasks == 1 { break }
        }
      }
    } catch is CancellationError { result.cancelled = true }
    catch { result.stopped = error.localizedDescription }
    return result
  }

  private static func transform(_ script: PythonScript, copy: Data, files: [SkillFile],
    progress: SkillFile.Progress
  ) async throws -> AuditedFile {
    let additional = script.combinesFiles ? files.count - 1 : 0
    let data = try await script.run(on: copy, additionalCount: additional, load: { index, remaining in
      try files[index + 1].additionalCopy(remaining: remaining)
    }, progress: progress)
    if script.combinesFiles {
      for file in files.dropFirst() { try Task.checkCancellation(); try file.verifyUnchanged() }
    }
    return data
  }
}
