// Standalone executable linked to the bundled YujiPython helper, like PythonSkillChecks.
import Foundation

struct VoiceError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

/// Only the model is replaced. Validation, transformation and publication use the real file path.
@MainActor private final class Generator {
  let replies: [String]
  var feedback: [String] = []

  init(_ replies: [String]) { self.replies = replies }

  func next(_ message: String) -> String {
    let index = feedback.count
    precondition(index < replies.count, "Unexpected generation attempt")
    feedback.append(message)
    return replies[index]
  }
}

@main @MainActor struct FileAutomationChecks {
  static func main() async throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("Yuji-Automation-\(UUID())", isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: dir) }
    func fixture(_ name: String, _ bytes: Data) throws -> SkillFile {
      let url = dir.appendingPathComponent(name)
      try bytes.write(to: url)
      return SkillFile(path: url.path)
    }
    func snapshot() throws -> [String: Data] {
      var files: [String: Data] = [:]
      for url in try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
        files[url.lastPathComponent] = try Data(contentsOf: url)
      }
      return files
    }

    let first = try fixture("甲.txt", Data("!alpha-431".utf8))
    let bad = try fixture("乙.txt", Data([0xff, 0x81]))
    let last = try fixture("丙.txt", Data("中文 beta".utf8))
    _ = try fixture("甲 - 处理后.txt", Data("keep".utf8))
    let originals = try snapshot()
    let instruction = "将文本逐个转为大写，输出 TXT"
    let upper = """
      # output: txt
      from yuji_progress import progress
      def process(data):
          result = data.decode('utf-8').upper()
          progress(1, 1)
          return result
      """
    let single = Generator([upper])
    var names: [String] = []
    var events: [SkillFile.Stage] = []
    let batch = await FileBatch.run(files: [first, bad, last], instruction: instruction, existing: nil,
      generate: { await single.next($0) },
      begin: { name, index, total in
        precondition(index == names.count + 1 && total == 3)
        names.append(name)
      }, progress: { events.append($0) })
    precondition(single.feedback == [""] && names == ["甲.txt", "乙.txt", "丙.txt"])
    precondition(!batch.successful && batch.stopped == nil && batch.failures.count == 1)
    precondition(batch.failures[0].contains("乙.txt") && batch.historySummary.contains("乙.txt"))
    let completed: [SkillFile.Stage] = [.copying, .processing, .reported(1), .auditing, .saving]
    precondition(events == completed + [.copying, .processing] + completed)
    let texts = try batch.outputs.map { try String(contentsOf: $0.url, encoding: .utf8) }
    precondition(texts == ["!ALPHA-431", "中文 BETA"] && batch.outputs[0].url.lastPathComponent == "甲 - 处理后 2.txt")
    let afterBatch = try snapshot()
    precondition(afterBatch.count == originals.count + 2 && originals.allSatisfy { afterBatch[$0.key] == $0.value })
    print("PASS one generation, per-file progress, incompatible input skipped and collisions preserved")

    let noModel: FileScriptLoop.Generate = { _ in fatalError("A saved program called the generator") }
    let reused = await FileBatch.run(files: [first], instruction: instruction, existing: batch.program, generate: noModel)
    let reusedText = try reused.outputs.map { try String(contentsOf: $0.url, encoding: .utf8) }
    precondition(reused.successful && reusedText == ["!ALPHA-431"] && reused.outputs[0].url != batch.outputs[0].url)

    precondition(!FileScriptLoop.combines("每个文件内分别合并重复行"))
    precondition(!FileScriptLoop.combines("逐个转大写，不要合并"))
    let incomplete = """
      # output: txt
      from yuji_progress import progress
      def process_many(files):
          progress(1, 1)
          return files[0]
      """
    let merge = Generator([incomplete, """
      # output: txt
      from yuji_progress import track
      def process_many(files):
          return b'|'.join(track(files))
      """])
    events.removeAll()
    let combined = await FileBatch.run(files: [last, first], instruction: "按顺序合并文本，输出 TXT", existing: nil,
      generate: { await merge.next($0) }, progress: { events.append($0) })
    precondition(merge.feedback.count == 2 && merge.feedback.last!.contains("两份文本") && combined.successful && combined.combined && combined.total == 2)
    let mergedText = try combined.outputs.map { try String(contentsOf: $0.url, encoding: .utf8) }
    precondition(mergedText == ["中文 beta|!alpha-431"] && events.contains(.reported(1)) && events.last == .saving)
    precondition(combined.auditSummary?.contains("合并内容和顺序") == true)
    print("PASS saved program reuse and ordered process_many merge")

    // Pass the synthetic fixture but fail UTF-8 validation on the actual input.
    let broken = upper.replacingOccurrences(of: "return result", with: "return bytes([255]) if data.startswith(b'!') else result")
    let repair = Generator([broken, upper])
    var rounds: [Int] = []
    events.removeAll()
    let repaired = await FileBatch.run(files: [first], instruction: instruction, existing: nil,
      generate: { await repair.next($0) }, attempt: { n, limit in precondition(limit == 5); rounds.append(n) },
      progress: { events.append($0) })
    precondition(rounds == [1, 2] && repair.feedback[1].contains(broken) && !repair.feedback[1].contains("alpha-431"))
    let repairedText = try repaired.outputs.map { try String(contentsOf: $0.url, encoding: .utf8) }
    precondition(repaired.successful && repaired.program?.code == upper && repairedText == ["!ALPHA-431"])
    precondition(events.filter { $0 == .reported(1) }.count == 2 && events.filter { $0 == .saving }.count == 1)
    print("PASS real-input validation repaired before publication without exposing file data")

    // This is valid Python, produces valid UTF-8 and reports 100%. Only an independent audit catches it.
    let wrong = upper.replacingOccurrences(of: "return result", with: "return data if data.startswith(b'!') else result")
    let fixContent = Generator([wrong, upper])
    events.removeAll()
    let fixed = await FileBatch.run(files: [first], instruction: instruction, existing: nil,
      generate: { await fixContent.next($0) }, progress: { events.append($0) })
    precondition(fixed.successful && fixed.canSaveSkill && fixed.program?.code == upper)
    precondition(fixContent.feedback.count == 2 && fixContent.feedback[1].contains("结果审计未通过"))
    precondition(!fixContent.feedback[1].contains("alpha-431") && !fixContent.feedback[1].contains("甲.txt"))
    precondition(events.filter { $0 == .auditing }.count == 2 && events.filter { $0 == .saving }.count == 1)
    precondition(fixed.auditSummary?.contains("全文转大写") == true && fixed.auditSummary?.contains("自动修正") == true)
    let corrected = try Data(contentsOf: fixed.outputs[0].url)
    precondition(corrected == Data("!ALPHA-431".utf8))
    let partial = await FileBatch.run(files: [first, last], instruction: instruction, existing: nil,
      generate: { _ in wrong })
    precondition(partial.outputs.count == 1 && partial.failures.count == 1 && partial.auditFailures == 1)
    precondition(!partial.canSaveSkill && partial.historySummary.contains("甲.txt") && !partial.historySummary.contains("alpha-431"))
    precondition(partial.auditSummary?.contains("1 份结果未通过审计") == true)
    let unknown = await FileBatch.run(files: [first], instruction: "改写为诗歌", existing: .python(
      try PythonScript(upper, instruction: "改写为诗歌")), generate: noModel)
    precondition(unknown.auditSummary?.contains("未核对具体内容") == true)
    print("PASS valid but incorrect output repaired, partial batch quarantined, honest audit coverage")

    let third = try fixture("丁.txt", Data("private-message".utf8))
    let omitLast = merge.replies[1].replacingOccurrences(of: "track(files)", with: "track(files[:2])")
    let repairMerge = Generator([omitLast, merge.replies[1]])
    let restored = await FileBatch.run(files: [last, first, third], instruction: "按顺序合并文本，输出 TXT", existing: nil,
      generate: { await repairMerge.next($0) })
    precondition(restored.successful && restored.repairedAudit && restored.outputs.count == 1)
    precondition(repairMerge.feedback[1].contains("合并结果") && !repairMerge.feedback[1].contains("private-message"))
    let restoredText = try String(contentsOf: restored.outputs[0].url, encoding: .utf8)
    precondition(restoredText == "中文 beta|!alpha-431|private-message")
    print("PASS real three-file merge audited even after two-file sample passed")

    precondition(FileScriptLoop.limit == 5 && FileScriptLoop.timeLimit == .seconds(250))
    let wrongAttempts = (1...5).map { wrong + "\n# \($0)" }
    let fifth = Generator(wrongAttempts.dropLast() + [upper])
    rounds.removeAll()
    events.removeAll()
    let fifthResult = await FileBatch.run(files: [first], instruction: instruction, existing: nil,
      generate: { await fifth.next($0) }, attempt: { n, limit in precondition(limit == 5); rounds.append(n) },
      progress: { events.append($0) })
    precondition(rounds == [1, 2, 3, 4, 5] && fifthResult.successful && fifthResult.program?.code == upper)
    precondition(events.filter { $0 == .auditing }.count == 5 && events.filter { $0 == .saving }.count == 1)
    print("PASS fifth attempt recovers from four audit failures, exactly one publication")

    let beforeFailures = try snapshot()
    events.removeAll()
    let stale = await FileBatch.run(files: [first], instruction: instruction,
      existing: .python(try PythonScript(wrong, instruction: instruction)), generate: noModel,
      progress: { events.append($0) })
    precondition(stale.auditFailures == 1 && !stale.canSaveSkill && stale.outputs.isEmpty && events.last == .auditing)
    let attempts = Generator(wrongAttempts)
    let rejected = await FileBatch.run(files: [first], instruction: instruction, existing: nil,
      generate: { await attempts.next($0) })
    precondition(attempts.feedback.count == 5 && rejected.outputs.isEmpty && rejected.summary.contains("第5轮"))
    precondition(rejected.auditFailures == 1 && !rejected.canSaveSkill)
    let duplicate = Generator([wrong, wrong])
    let rejectedAgain = await FileBatch.run(files: [first], instruction: instruction, existing: nil,
      generate: { await duplicate.next($0) })
    precondition(rejectedAgain.summary.contains("重复") && rejectedAgain.auditFailures == 1)
    let interrupted = await Task {
      await FileBatch.run(files: [first], instruction: instruction, existing: batch.program,
        generate: noModel, progress: { stage in
          if stage == .auditing { withUnsafeCurrentTask { $0?.cancel() } }
        })
    }.value
    precondition(interrupted.cancelled && interrupted.outputs.isEmpty)
    print("PASS rejected saved skill, five-attempt and duplicate limits, cancellation before publication")
    let invalid = (1...5).map { broken.replacingOccurrences(of: "[255]", with: "[255, \($0)]") }
    let exhausted = Generator(invalid)
    let failed = await FileBatch.run(files: [first], instruction: instruction, existing: nil,
      generate: { await exhausted.next($0) })
    precondition(exhausted.feedback.count == 5 && failed.program == nil && failed.outputs.isEmpty)
    precondition(failed.summary.contains("第5轮"))
    let repeatModel = Generator([broken, broken])
    let repeated = await FileBatch.run(files: [first], instruction: instruction, existing: nil,
      generate: { await repeatModel.next($0) })
    precondition(repeatModel.feedback.count == 2 && repeated.summary.contains("重复") && repeated.outputs.isEmpty)
    print("PASS exactly five distinct failures and immediate stop on repeated failure")

    // This independent inference task ignores cancellation of its caller.
    let delayed = Task.detached {
      try await Task.sleep(for: .seconds(1))
      return upper
    }
    let start = ContinuousClock.now
    do {
      _ = try await FileScriptLoop.prepare(instruction: instruction, many: false, timeout: .milliseconds(80),
        generate: { _ in try await delayed.value }, trial: { _ in fatalError("Late trial") })
      fatalError("Generation exceeded its deadline")
    } catch let error as VoiceError {
      precondition(error.message.contains("超时") && start.duration(to: .now) < .milliseconds(800))
    }
    let slow = try PythonScript("""
      # output: txt
      import time
      from yuji_progress import progress
      def process(data):
          progress(1, 2)
          time.sleep(0.6)
          return data
      """, instruction: instruction)
    events.removeAll()
    let task = Task {
      await FileBatch.run(files: [first, last], instruction: instruction, existing: .python(slow),
        generate: noModel, progress: { events.append($0) })
    }
    for _ in 0..<100 {
      if events.last == .reported(0.5) { break }
      try await Task.sleep(for: .milliseconds(25))
    }
    task.cancel()
    let cancelled = await task.value
    precondition(cancelled.cancelled && cancelled.outputs.isEmpty && events.last == .reported(0.5))
    _ = try await delayed.value
    let afterCancel = try snapshot()
    precondition(beforeFailures == afterCancel)
    print("PASS uncooperative generator deadline, in-flight cancellation and no late publication")

    let stuck = try PythonScript("""
      # output: txt
      import time
      def process(data):
          if data.startswith(b'!'):
              time.sleep(60)
          return data
      """, instruction: instruction)
    names.removeAll()
    let began = ContinuousClock.now
    let stopped = await FileBatch.run(files: [first, last], instruction: instruction, existing: .python(stuck),
      generate: noModel, begin: { name, _, _ in names.append(name) })
    precondition(names == ["甲.txt"] && stopped.stopped != nil && stopped.failures.count == 1)
    precondition(stopped.failures[0].contains("超时") && began.duration(to: .now) < .seconds(20))
    let final = try snapshot()
    precondition(stopped.outputs.isEmpty && final == beforeFailures)
    print("PASS stalled script stopped the entire batch without publishing or modifying inputs")
  }
}
