import AVFoundation
import AppKit
import MLX

struct Evaluation {
  static func drafts(_ path: String) async throws {
    struct Input: Decodable {
      let tag: String, raw: String, lang: String
      let hints: String?
    }
    let rows = try JSONDecoder().decode([Input].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    let writer = Writer()
    for row in rows {
      let start = now()
      let result = try await writer.routedDraft(Transcript(text: row.raw, language: row.lang),
        mode: .dictate, hints: row.hints ?? "")
      let record: [String: Any] = ["tag": row.tag, "raw": row.raw, "text": result.text,
        "dictation_route": result.usedWriter ? "writer" : "direct", "draft_s": now() - start]
      FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: record) + Data([10]))
    }
  }

  static func run(_ args: [String]) async throws {
    let asr = SpeechEngine()
    let writer = Writer()
    let list =
      try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[0])))
      as! [[String: Any]]
    for entry in list {
      let file = entry["file"] as! String
      let terms = entry["terms"] as? [String] ?? []
      let samples = try Microphone.file(URL(fileURLWithPath: file))
      let start = now()
      let mode = VoiceMode(rawValue: entry["mode"] as? String ?? "dictate") ?? .dictate
      let hints = terms.isEmpty ? "" : "Preferred spellings: " + terms.joined(separator: ", ")
      let rawOnly = entry["rawOnly"] as? Bool == true
      let pipeline =
        (!rawOnly && mode == .dictate)
        ? SegmentDraftPipeline(writer: writer, mode: .dictate, hintsProvider: { _ in hints })
        : nil
      let recorded = try await readRecording(samples, using: asr, terms: terms, pipeline: pipeline)
      let transcript = recorded.transcript
      let asrSeconds = recorded.asrSeconds
      let result: String
      var tailWriterSeconds: Double?
      var dictationRoute: String?
      if transcript.text.isEmpty || rawOnly {
        result = transcript.text
      } else if mode == .rewrite {
        guard let source = entry["source"] as? String, !source.isEmpty else {
          throw VoiceError("改写需要清单中的 source 原文。")
        }
        result = try await writer.rewrite(source, instruction: transcript.text)
      } else if let pipeline {
        let finished = try await pipeline.finish()
        result = finished.draft
        tailWriterSeconds = finished.tailWriterSeconds
        dictationRoute = finished.usedWriter ? "writer" : "direct"
      } else {
        result = try await writer.write(transcript, mode: mode, hints: hints)
      }
      var rec: [String: Any] = [
        "file": file, "tag": entry["tag"] ?? "", "mode": mode.rawValue, "lang": transcript.language,
        "raw": transcript.text, "text": result, "asr_s": asrSeconds, "total_s": now() - start,
        "audio_s": Double(samples.count) / Double(AudioStream.sampleRate),
        "speech_segments": recorded.segments.map { segment in
          ["stage": !segment.classifiedAsSpeech ? "classifier_rejected" :
            (segment.transcript.text.isEmpty ? "decoder_empty" : "transcribed"),
           "classifier_s": segment.classifierSeconds, "gpu_wait_s": segment.queueSeconds,
           "decoder_s": segment.decoderSeconds] as [String: Any]
        },
      ]
      if let tailWriterSeconds { rec["tail_writer_s"] = tailWriterSeconds }
      if let dictationRoute { rec["dictation_route"] = dictationRoute }
      let json = try JSONSerialization.data(withJSONObject: rec, options: [.sortedKeys])
      FileHandle.standardOutput.write(json)
      FileHandle.standardOutput.write(Data([10]))
    }
    await asr.releaseModels()
    await writer.releaseModels()
  }
}

// Replay the same chunking used by the recording timer, without waiting for the microphone.
private func readRecording(
  _ samples: [Float], using speech: SpeechEngine, terms: [String],
  pipeline: SegmentDraftPipeline? = nil
) async throws -> (transcript: Transcript, asrSeconds: Double, segments: [SpeechEngine.Recognition]) {
  let stream = AudioStream()
  let blockSize = AudioStream.sampleRate / 10
  var segments: [SpeechEngine.Recognition] = []
  var asrSeconds = 0.0
  func recognize(_ audio: [Float]) async throws {
    let t0 = now()
    let segment = try await speech.recognize(audio, terms: terms)
    asrSeconds += now() - t0
    segments.append(segment)
    if !segment.transcript.text.isEmpty, let pipeline {
      await pipeline.append(segment.transcript)
    }
  }
  for start in stride(from: 0, to: samples.count, by: blockSize) {
    let end = min(start + blockSize, samples.count)
    samples[start..<end].withUnsafeBufferPointer { stream.append($0) }
    if end < samples.count, let audio = stream.chunk(final: false) { try await recognize(audio) }
  }
  if let tail = stream.chunk(final: true) { try await recognize(tail) }
  let parts = segments.map(\.transcript).filter { !$0.text.isEmpty }
  let joined = parts.isEmpty ? Transcript(text: "", language: "") : try Transcript.joined(parts)
  return (joined, asrSeconds, segments)
}

@MainActor final class OverlayReplay: NSObject, NSApplicationDelegate {
  let overlay = VoiceOverlay()
  var timer: Timer?
  let audio: [Float]
  let directory: URL
  init(_ file: String, _ output: String) throws {
    audio = try Microphone.file(URL(fileURLWithPath: file))
    directory = URL(fileURLWithPath: output)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    let start = now()
    func save(_ name: String) {
      guard let rep = overlay.bar.bitmapImageRepForCachingDisplay(in: overlay.bar.bounds) else {
        return
      }
      overlay.bar.cacheDisplay(in: overlay.bar.bounds, to: rep)
      try? rep.representation(using: .png, properties: [:])?.write(
        to: directory.appendingPathComponent(name + ".png"))
    }
    let stream = AudioStream()
    var displayFrames: [Double] = []
    overlay.bar.onFrame = { ts in
      displayFrames.append(ts)
    }
    let targetScreen = NSScreen.screens.max(by: { $0.maximumFramesPerSecond < $1.maximumFramesPerSecond })
    overlay.show(.listening(.dictate), on: targetScreen)
    CATransaction.flush()
    let info = "\(overlay.panel.windowNumber)\n"
    try? info.write(
      to: directory.appendingPathComponent("window.txt"), atomically: true, encoding: .utf8)
    var lastOffset = 0
    var phase = 0
    let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [self] timer in
      MainActor.assumeIsolated {
        let elapsed = now() - start
        if elapsed > 1.1 && elapsed < 5.5 {
          let offset = min(audio.count, Int(max(0, elapsed - 1.1) * 16000))
          if offset > lastOffset {
            audio[lastOffset..<offset].withUnsafeBufferPointer { stream.append($0) }
            lastOffset = offset
          }
          let bands = stream.meterBands()
          overlay.bar.meter(
            VoiceSample(level: bands.level, low: bands.low, mid: bands.mid, high: bands.high))
        } else {
          overlay.bar.meter(.silent)
        }
        switch phase {
        case 0 where elapsed > 0.7:
          save("idle")
          phase += 1
        case 1 where elapsed > 2.6:
          save("speaking")
          phase += 1
        case 2 where elapsed > 3.6:
          overlay.show(.listening(.translate))
          phase += 1
        case 3 where elapsed > 4.2:
          save("translate")
          phase += 1
        case 4 where elapsed > 4.6:
          overlay.show(.listening(.rewrite))
          phase += 1
        case 5 where elapsed > 5.2:
          save("rewrite")
          phase += 1
        case 6 where elapsed > 5.6:
          overlay.show(.thinking)
          phase += 1
        case 7 where elapsed > 6.1:
          save("processing")
          phase += 1
        case 8 where elapsed > 6.4:
          overlay.show(.notice("成稿已复制到剪贴板"))
          phase += 1
        case 9 where elapsed > 6.9:
          save("notice")
          phase += 1
        case 10 where elapsed > 7.1:
          overlay.hide()
          phase += 1
        case 11 where elapsed > 7.4:
          timer.invalidate()
          overlay.bar.onFrame = nil
          try? JSONSerialization.data(withJSONObject: displayFrames).write(
            to: directory.appendingPathComponent("callbacks.json"))
          NSApp.terminate(nil)
        default: break
        }
      }
    }
    self.timer = t
    RunLoop.main.add(t, forMode: .common)
  }
}
enum SkillMatchingCheck {
  struct Fixture: Decodable {
    struct Skill: Decodable {
      let name: String
      let instruction: String
      let phrases: [String]
    }
    struct Scenario: Decodable {
      let request: String
      let expected: [String]
      let file: String?
      let source: String?
      let outputContains: [String]?
      let outputOmits: [String]?
    }
    let skills: [Skill]
    let cases: [Scenario]
  }

  static func run(_ path: String) async throws {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    let fixture = try JSONDecoder().decode(Fixture.self, from: data)
    let skills = fixture.skills.map {
      VoiceSkill(name: $0.name, instruction: $0.instruction, phrases: $0.phrases)
    }
    let writer = Writer()
    let speech = SpeechEngine()
    _ = try await writer.container()
    var failures = 0
    for scenario in fixture.cases {
      let request: String
      if let file = scenario.file {
        request = try await readRecording(Microphone.file(URL(fileURLWithPath: file)), using: speech,
          terms: Array(skills.prefix(12).map(\.name))).transcript.text
      } else {
        request = scenario.request
      }
      let start = now()
      let route = try await writer.matchSkill(request, in: skills)
      let actual: [String]
      switch route {
      case .rewrite: actual = ["rewrite"]
      case .missing: actual = ["missing"]
      case .skills(let matches): actual = matches.map(\.name)
      }
      let routingTime = (now() - start) * 1000
      var passed = Set(actual) == Set(scenario.expected)
      var row: [String: Any] = [
        "request": scenario.request, "transcript": request, "actual": actual,
        "expected": scenario.expected, "routing_ms": routingTime,
      ]
      if passed, let source = scenario.source {
        let output: String
        switch route {
        case .rewrite: output = try await writer.rewrite(source, instruction: request)
        case .skills(let matches): output = try await writer.runSkill(matches[0], on: source)
        case .missing: throw VoiceError("没有匹配的技能或改写指令。")
        }
        row["output"] = output
        passed = (scenario.outputContains ?? []).allSatisfy { output.contains($0) }
          && (scenario.outputOmits ?? []).allSatisfy { !output.contains($0) }
      }
      row["passed"] = passed
      if !passed { failures += 1 }
      let encoded = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
      FileHandle.standardOutput.write(encoded + Data([10]))
    }
    if failures > 0 { throw VoiceError("\(failures) 个技能匹配用例未通过。") }
  }
}

enum PipelineCheck {
  private static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw VoiceError("PipelineCheck failed: " + message) }
  }

  static func run() throws {
    try check(
      !SegmentBoundary.canCommit(
        head: "明天送到东门，请确认一下是否需要提前准备收货单。",
        next: "不对，送到西门。"
      ),
      "Cross-segment retraction should block commit")
    try check(
      !SegmentBoundary.canCommit(
        head: "第一，先检查今天所有迁移完成的数据表和索引。",
        next: "第二，通知财务同事核对报表。"
      ),
      "Cross-segment enumeration should block commit")
    try check(
      !SegmentBoundary.canCommit(
        head: "这次我们把工作重点放在迁移进度",
        next: "然后再核对一下账单。"
      ),
      "Incomplete sentence without terminal punctuation should block commit")
    try check(
      !SegmentBoundary.canCommit(
        head: "这个需求今天一定要先确认方案，确认方案。",
        next: "确认方案之后再安排开发。"
      ),
      "Cross-seam stutter should block commit")
    try check(
      SegmentBoundary.canCommit(
        head: "早班开门时发现南侧窗台上有一小片积水，窗框摸起来是干的。",
        next: "水印一直延伸到旁边那盆绿植。"
      ),
      "Clean complete sentence should commit")

    let joinedZh = SegmentBoundary.joinDrafts([
      "早班开门时发现南侧窗台上有一小片积水",
      "水印一直延伸到旁边那盆绿植",
    ])
    try check(
      joinedZh == "早班开门时发现南侧窗台上有一小片积水。水印一直延伸到旁边那盆绿植",
      "Expected Chinese inter-segment period without final period, got: \(joinedZh)")
    let joinedEn = SegmentBoundary.joinDrafts(["First sentence", "Second sentence"])
    try check(
      joinedEn == "First sentence. Second sentence",
      "Expected English inter-segment period + space, got: \(joinedEn)")

    let stream = AudioStream()
    let blockSize = AudioStream.sampleRate / 10
    var synthetic = [Float](repeating: 0, count: blockSize)
    for i in 0..<blockSize {
      let t = Float(i) / Float(AudioStream.sampleRate)
      synthetic[i] = 0.25 * sin(2 * Float.pi * 220 * t) + 0.15 * sin(2 * Float.pi * 440 * t)
    }
    var chunks: [[Float]] = []
    for _ in 0..<330 {
      synthetic.withUnsafeBufferPointer { stream.append($0) }
      if let chunk = stream.chunk(final: false) { chunks.append(chunk) }
    }
    if let tail = stream.chunk(final: true) { chunks.append(tail) }
    let totalSamples = chunks.reduce(0) { $0 + $1.count }
    try check(chunks.count >= 2, "Expected hard max cap to split 33s continuous audio")
    try check(chunks[0].count <= AudioStream.sampleRate * 32, "First chunk exceeded hard 32s cap")
    try check(totalSamples == 330 * blockSize, "Lost or duplicated samples across split")

    let m17b = LibraryModel(
      name: "Qwen3-ASR-1.7B-4bit（高精度）", role: .speech,
      repository: "mlx-community/Qwen3-ASR-1.7B-4bit",
      revision: "78a389c776a5483b2d0d4ea5494e11012e0d6159")
    let m06b = LibraryModel(
      name: "Qwen3-ASR-0.6B-4bit（轻量）", role: .speech,
      repository: "mlx-community/Qwen3-ASR-0.6B-4bit",
      revision: "313d850181767edf09f00a9c289becca70e58cd0")
    let m4b = LibraryModel(
      name: "Qwen3-4B-Instruct-2507-4bit", role: .writer,
      repository: "mlx-community/Qwen3-4B-Instruct-2507-4bit",
      revision: "50d427756c6b1b2fe0c0a10f67fbda1fc8e82c1b")
    let custom = LibraryModel(name: "Custom-ASR", role: .speech, folder: "/tmp/custom-asr")

    var mergedIDs = Set<String>()
    let merged = ModelLibrary.mergeCatalog(
      existing: [m06b, m4b, custom], builtIn: [m17b, m06b, m4b], mergedIDs: &mergedIDs)
    try check(merged.changed, "Expected new 1.7B built-in model to be merged")
    try check(merged.entries.count == 4, "Expected 4 entries after merge")
    try check(merged.entries.contains { $0.id == m17b.id }, "Expected 1.7B entry added")
    try check(merged.entries.contains { $0.id == custom.id }, "Expected custom entry preserved")

    let afterRemoval = ModelLibrary.mergeCatalog(
      existing: [m06b, m4b, custom], builtIn: [m17b, m06b, m4b], mergedIDs: &mergedIDs)
    try check(!afterRemoval.changed, "Expected removed built-in model not to be re-added")

    let rec24 = ModelLibrary.recommendedDefault(
      for: .speech, in: [m17b, m06b], physicalBytes: 24 * 1024 * 1024 * 1024)
    try check(rec24?.id == m17b.id, "24 GiB should recommend 1.7B")

    let rec16 = ModelLibrary.recommendedDefault(
      for: .speech, in: [m17b, m06b], physicalBytes: 16 * 1024 * 1024 * 1024)
    try check(rec16?.id == m06b.id, "16 GiB should recommend 0.6B")

    let result = [
      "pipelineChecks": true,
      "memoryProfileMB": MemoryProfile.shared.cacheLimitBytes / (1024 * 1024),
      "eagerWarmWriter": MemoryProfile.shared.eagerWarmWriter,
    ] as [String: Any]
    let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
    FileHandle.standardOutput.write(data + Data([10]))
  }

  static func installModel(_ query: String) async throws {
    let entries = try ModelLibrary.entries()
    guard let model = entries.first(where: { $0.id == query || $0.name.contains(query) || ($0.repository?.contains(query) == true) })
    else { throw VoiceError("找不到匹配模型：" + query) }
    try await ModelInstaller().install(model) { text, _ in
      FileHandle.standardError.write(Data((text + "\n").utf8))
    }
    var ids: [String: String] = [:]
    if let data = try? Data(contentsOf: ModelLibrary.selection),
      let existing = try? JSONDecoder().decode([String: String].self, from: data)
    {
      ids = existing
    }
    ids[model.role.rawValue] = model.id
    try JSONEncoder().encode(ids).write(to: ModelLibrary.selection, options: .atomic)
    let info = try JSONSerialization.data(
      withJSONObject: ["installed": model.name, "id": model.id, "role": model.role.rawValue],
      options: [.sortedKeys])
    FileHandle.standardOutput.write(info + Data([10]))
  }
}

enum PersonalizationCheck {
  static func run(_ directory: String) throws {
    let db = URL(fileURLWithPath: directory).appendingPathComponent(UUID().uuidString + ".sqlite")
    let lex = Lexicon(at: db)
    lex.add(["API", "Alex"])
    let manual = lex.snapshot(app: "mail")
    let raw = "请把 PLATE 的 API 文档发给 Alex。"
    let edited = "请把 Plaid 的 API 文档发给 Alex。"
    lex.observe(original: raw, corrected: edited, app: "mail")
    let learned = lex.snapshot(app: "mail")
    let formatBefore = "这是百分之十五的预算。"
    let formatAfter = "这是15%的预算。"
    for _ in 0..<3 { lex.observe(original: formatBefore, corrected: formatAfter, app: "mail") }
    let style = lex.snapshot(app: "mail")
    let outside = lex.snapshot(app: "chat")
    lex.observe(original: "预算是15万。", corrected: "预算是50万。", app: "mail")
    let reopened = Lexicon(at: db)
    var results = [
      ("explicit dictionary", manual.recognitionTerms(app: "", context: "").contains("API")),
      (
        "single correction in matching context",
        learned.hints(app: "mail", text: raw).contains("Plaid")
      ),
      (
        "unrelated plate context",
        !learned.hints(app: "mail", text: "I washed my dinner plate.").contains("Plaid")
      ),
      ("app-specific formatting", !style.styles.isEmpty && outside.styles.isEmpty),
      ("numbers are not vocabulary", !lex.terms.contains { $0.word == "50" || $0.word == "5" }),
      ("persistent learning", reopened.terms.contains { $0.word == "Plaid" }),
    ]
    let spoken = "Please open the Sponsra project."
    let draft = "Please open the Sponsra project"
    let fixed = "Please open the Spontra project"
    guard let record = lex.record(raw: spoken, mode: .dictate, app: "mail") else {
      throw VoiceError("没有保存识别记录。")
    }
    results.append(("raw survives unfinished draft", reopened.history().first?.raw == spoken))
    lex.saveDraft(draft, id: record)
    lex.correct(id: record, original: draft, corrected: fixed, app: "mail", learn: true)
    lex.correct(id: record, original: draft, corrected: fixed, app: "mail", learn: true)
    let saved = Lexicon(at: db)
    let entry = saved.history().first
    results.append(
      (
        "raw, draft and correction survive restart",
        entry?.raw == spoken && entry?.draft == draft && entry?.corrected == fixed
      ))
    let vocabulary = saved.snapshot(app: "other")
    results.append(
      (
        "first spelling correction reaches next empty editor",
        vocabulary.recognitionTerms(app: "other", context: "").contains("Spontra")
          && saved.terms.first(where: { $0.word == "Spontra" })?.count == 1
      ))
    lex.observe(original: "Sponsra and Nutino", corrected: "Spontra and Nuteno", app: "mail")
    results.append(
      (
        "two independent names",
        lex.terms.contains { $0.word == "Nuteno" }
          && lex.terms.first(where: { $0.word == "Spontra" })?.count == 2
      ))
    let fresh = Lexicon(
      at: db.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".sqlite"))
    fresh.observe(original: "请打开 Sponsor 项目", corrected: "请打开 Spontra 项目", app: "chat")
    results.append(
      (
        "mixed-language spelling correction",
        fresh.snapshot(app: "chat").recognitionTerms(app: "chat", context: "").contains("Spontra")
      ))
    lex.deleteRecord(record)
    results.append(("history deletion is persistent", reopened.history().isEmpty))
    if let id = lex.terms.first(where: { $0.word == "Plaid" })?.id { lex.delete(id) }
    results.append(("forget immediately", !Lexicon(at: db).terms.contains { $0.word == "Plaid" }))
    let csv = "word\n" + (0..<1000).map { "Product-\($0)" }.joined(separator: "\n")
    let start = now()
    let imported = DictionaryView.csv(csv)
    lex.add(imported)
    let elapsed = now() - start
    let large = lex.snapshot(app: "mail")
    let rankingStart = now()
    let preferred = large.recognitionTerms(app: "mail", context: "请检查 Product-0 的版本。")
    results.append(
      (
        "1000-row CSV import under 2 seconds",
        imported.count == 1000 && large.terms.count >= 1000 && elapsed < 2
      ))
    results.append(
      (
        "1000-word relevant selection under 100ms",
        preferred.contains("Product-0") && now() - rankingStart < 0.1
      ))
    let data = try JSONSerialization.data(
      withJSONObject: Dictionary(uniqueKeysWithValues: results), options: .sortedKeys)
    FileHandle.standardOutput.write(data)
    if results.contains(where: { !$0.1 }) { throw VoiceError("personalization check failed") }
  }
}

@MainActor enum SystemChecks {
  static func microphone(_ path: String, rounds: Int) async throws {
    let authorized = AVCaptureDevice.authorizationStatus(for: .audio)
    var measurements: [Double] = []
    if authorized == .authorized {
      let input = Microphone()
      for _ in 0..<rounds {
        let stream = AudioStream()
        let start = now()
        try await withCheckedThrowingContinuation {
          (continuation: CheckedContinuation<Void, Error>) in
          input.begin(stream) { e in
            if let e { continuation.resume(throwing: e) } else { continuation.resume() }
          }
        }
        for _ in 0..<80 {
          if stream.firstTime() != nil { break }
          try await Task.sleep(for: .milliseconds(8))
        }
        if let first = stream.firstTime() { measurements.append((first - start) * 1000) }
        await withCheckedContinuation { continuation in input.end { continuation.resume() } }
        try await Task.sleep(for: .milliseconds(120))
      }
    }
    let json: [String: Any] = [
      "microphoneStatus": authorized.rawValue, "accessibility": AXIsProcessTrusted(),
      "firstAudioMs": measurements,
    ]
    try JSONSerialization.data(withJSONObject: json).write(to: URL(fileURLWithPath: path))
  }
  static func place(_ manifest: String, _ path: String, codex: Bool = false) async throws {
    let speech = SpeechEngine()
    let writer = Writer()
    let cases =
      try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: manifest)))
      as! [[String: Any]]
    var results: [[String: Any]] = []
    for c in cases {
      guard let t = EditTarget.capture(),
        t.appID == (codex ? "com.openai.codex" : "local.yuji.acceptance"),
        !codex
          || (cases.count == 1 && t.initial == "" && t.range == NSRange(location: 0, length: 0))
      else {
        throw VoiceError("专用验收文本框没有焦点。")
      }
      let input = try Microphone.file(URL(fileURLWithPath: c["file"] as! String))
      let start = now()
      let raw = try await speech.read(input, terms: [])
      let result = try await writer.write(
        raw, mode: VoiceMode(rawValue: c["mode"] as? String ?? "") ?? .dictate, hints: "")
      let generated = now() - start
      let inserted = await t.insert(result)
      let visible =
        inserted
        && (codex
          ? EditTarget.capture()?.initial == result : t.editedFragment(original: result) == result)
      let landed = now()
      var restored = false
      if codex && visible {
        var remaining = result
        while !remaining.isEmpty {
          guard let current = EditTarget.capture(), current.appID == t.appID,
            current.initial == remaining,
            current.range == NSRange(location: remaining.utf16.count, length: 0)
          else { break }
          for down in [true, false] {
            CGEvent(
              keyboardEventSource: CGEventSource(stateID: .combinedSessionState), virtualKey: 51,
              keyDown: down)?.postToPid(t.pid)
          }
          remaining.removeLast()
          for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(8))
            if EditTarget.capture()?.initial == remaining { break }
          }
        }
        restored = EditTarget.capture()?.initial == ""
      }
      results.append([
        "tag": c["tag"] ?? "", "mode": c["mode"] ?? "dictate", "trusted": AXIsProcessTrusted(),
        "written": visible, "result": result, "generation": generated, "endToField": landed - start,
        "codexProbeRestored": restored,
      ])
      if !visible { break }
    }
    try JSONSerialization.data(withJSONObject: results, options: .prettyPrinted).write(
      to: URL(fileURLWithPath: path))
    await speech.releaseModels()
    await writer.releaseModels()
  }
}

enum ComprehensiveBenchmark {
  static func run(_ manifestPath: String) async throws {
    let data = try Data(contentsOf: URL(fileURLWithPath: manifestPath))
    guard let jobs = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
      throw VoiceError("综合评测清单必须是 JSON 对象数组。")
    }
    let asr = SpeechEngine()
    let writer = Writer()
    var usedASR = false
    var usedWriter = false

    for job in jobs {
      let id = job["id"] as? String ?? ""
      let type = job["type"] as? String ?? ""
      var output: [String: Any]
      do {
        switch type {
        case "edit_capture":
          output = try await runEditCapture(job, writer: writer, usedWriter: &usedWriter)
        case "style_adapt":
          output = try await runStyleAdapt(
            job, asr: asr, writer: writer, usedASR: &usedASR, usedWriter: &usedWriter)
        case "sentence_probe":
          output = try await runSentenceProbe(
            job, asr: asr, writer: writer, usedASR: &usedASR, usedWriter: &usedWriter)
        default:
          throw VoiceError("未知的综合评测任务类型：\(type)")
        }
      } catch {
        output = [
          "id": id,
          "type": type,
          "error": error.localizedDescription,
          "output": "",
        ]
      }
      let encoded = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
      FileHandle.standardOutput.write(encoded)
      FileHandle.standardOutput.write(Data([10]))
    }

    if usedASR { await asr.releaseModels() }
    if usedWriter { await writer.releaseModels() }
  }

  private static func createTempDB() throws -> (dir: URL, db: URL) {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("yuji-bench-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return (dir, dir.appendingPathComponent("Vocabulary.sqlite"))
  }

  private static func seedLexicon(_ lex: Lexicon, from job: [String: Any]) {
    if let initial = job["initial_terms"] as? [String], !initial.isEmpty {
      lex.add(initial)
    }
    let edits = job["edits"] as? [[String: Any]] ?? job["history_edits"] as? [[String: Any]] ?? []
    for edit in edits {
      let orig = edit["original"] as? String ?? ""
      let corr = edit["corrected"] as? String ?? ""
      let app = edit["app"] as? String ?? ""
      let repeatCount = max(1, edit["repeat"] as? Int ?? 1)
      let viaHistory = edit["via_history"] as? Bool ?? false
      let learn = edit["learn"] as? Bool ?? true
      let preferredName = edit["preferred_name"] as? String
      for _ in 0..<repeatCount {
        if viaHistory {
          if let rid = lex.record(raw: orig, mode: .dictate, app: app) {
            lex.saveDraft(orig, id: rid)
            lex.correct(
              id: rid, original: orig, corrected: corr, app: app,
              learn: learn, preferredName: preferredName)
          }
        } else if learn {
          lex.observe(original: orig, corrected: corr, app: app)
        }
      }
    }
  }

  private static func runEditCapture(
    _ job: [String: Any], writer: Writer, usedWriter: inout Bool
  ) async throws -> [String: Any] {
    let start = now()
    let (tempDir, dbURL) = try createTempDB()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    var lex = Lexicon(at: dbURL)
    seedLexicon(lex, from: job)

    if job["forget_style"] as? Bool == true {
      lex.forgetStyle()
    }
    if let deleteTerms = job["delete_terms"] as? [String], !deleteTerms.isEmpty {
      for targetWord in deleteTerms {
        if let found = lex.terms.first(where: {
          $0.word.caseInsensitiveCompare(targetWord) == .orderedSame
        }) {
          lex.delete(found.id)
        }
      }
    }
    if job["reopen_db"] as? Bool == true {
      lex = Lexicon(at: dbURL)
    }

    let serializedTerms: [[String: Any]] = lex.terms.map { term in
      [
        "word": term.word,
        "heard": term.heard,
        "app": term.app,
        "cues": term.cues.sorted(),
        "count": term.count,
        "manual": term.manual,
      ]
    }

    var probeResults: [[String: Any]] = []
    let probes = job["probes"] as? [[String: Any]] ?? []
    for probe in probes {
      let probeID = probe["probe_id"] as? String ?? ""
      let probeApp = probe["app"] as? String ?? ""
      let probeContext = probe["context"] as? String ?? ""
      let probeText = probe["text"] as? String ?? ""
      let runWriter = probe["run_writer"] as? Bool ?? false
      let rawLang = probe["raw_lang"] as? String ?? "zh"

      let vocab = lex.snapshot(app: probeApp)
      let recTerms = vocab.recognitionTerms(app: probeApp, context: probeContext)
      let hints = vocab.hints(app: probeApp, text: probeText)
      var probeOut: [String: Any] = [
        "probe_id": probeID,
        "app": probeApp,
        "recognition_terms": recTerms,
        "hints": hints,
        "styles": vocab.styles,
      ]
      if runWriter {
        usedWriter = true
        let wStart = now()
        let finished = try await writer.routedDraft(
          Transcript(text: probeText, language: rawLang), mode: .dictate, hints: hints)
        probeOut["draft_text"] = finished.text
        probeOut["used_writer"] = finished.usedWriter
        probeOut["writer_s"] = now() - wStart
      }
      probeResults.append(probeOut)
    }

    var result: [String: Any] = [
      "id": job["id"] ?? "",
      "type": "edit_capture",
      "elapsed_s": now() - start,
      "learned_terms": serializedTerms,
      "probes": probeResults,
    ]
    if let err = lex.storageError {
      result["storage_error"] = err
    }
    return result
  }

  private static func loadTranscript(
    from job: [String: Any], textKey: String, asr: SpeechEngine, terms: [String],
    usedASR: inout Bool
  ) async throws -> (transcript: Transcript, asrSeconds: Double) {
    if let file = job["file"] as? String, !file.isEmpty {
      usedASR = true
      let samples = try Microphone.file(URL(fileURLWithPath: file))
      let recording = try await readRecording(samples, using: asr, terms: terms)
      return (recording.transcript, recording.asrSeconds)
    }
    let text = job[textKey] as? String ?? ""
    let lang = job["lang"] as? String ?? "zh"
    return (Transcript(text: text, language: lang), 0.0)
  }

  private static func parseSkill(_ dict: [String: Any]) -> VoiceSkill {
    VoiceSkill(
      name: dict["name"] as? String ?? "",
      instruction: dict["instruction"] as? String ?? "",
      phrases: dict["phrases"] as? [String] ?? []
    )
  }

  private static func runStyleAdapt(
    _ job: [String: Any], asr: SpeechEngine, writer: Writer,
    usedASR: inout Bool, usedWriter: inout Bool
  ) async throws -> [String: Any] {
    let start = now()
    let id = job["id"] as? String ?? ""
    let track = job["track"] as? String ?? ""

    switch track {
    case "learned_dictation":
      let (tempDir, dbURL) = try createTempDB()
      defer { try? FileManager.default.removeItem(at: tempDir) }
      let lex = Lexicon(at: dbURL)
      seedLexicon(lex, from: job)

      let app = job["app"] as? String ?? ""
      let vocab = lex.snapshot(app: app)
      let recTerms = vocab.recognitionTerms(app: app, context: job["context"] as? String ?? "")
      let loaded = try await loadTranscript(
        from: job, textKey: "utterance", asr: asr, terms: recTerms, usedASR: &usedASR)
      let transcript = loaded.transcript
      let hints = vocab.hints(app: app, text: transcript.text)

      usedWriter = true
      let finished = try await writer.routedDraft(transcript, mode: .dictate, hints: hints)
      var out: [String: Any] = [
        "id": id,
        "type": "style_adapt",
        "track": track,
        "app": app,
        "raw": transcript.text,
        "output": finished.text,
        "used_writer": finished.usedWriter,
        "hints_applied": hints,
        "styles_learned": vocab.styles,
        "recognition_terms": recTerms,
        "asr_s": loaded.asrSeconds,
      ]
      if job["also_run_unadapted_baseline"] as? Bool == true {
        let baseline = try await writer.routedDraft(transcript, mode: .dictate, hints: "")
        out["unadapted_output"] = baseline.text
        out["unadapted_used_writer"] = baseline.usedWriter
      }
      out["latency_s"] = now() - start
      return out

    case "voice_rewrite":
      let source = job["source"] as? String ?? ""
      let loaded = try await loadTranscript(
        from: job, textKey: "instruction", asr: asr, terms: [], usedASR: &usedASR)
      let instruction = loaded.transcript.text
      usedWriter = true
      let output = try await writer.rewrite(source, instruction: instruction)
      return [
        "id": id,
        "type": "style_adapt",
        "track": track,
        "source": source,
        "instruction": instruction,
        "output": output,
        "asr_s": loaded.asrSeconds,
        "latency_s": now() - start,
      ]

    case "voice_skill":
      guard let skillDict = job["skill"] as? [String: Any] else {
        throw VoiceError("voice_skill 任务缺少 skill 定义。")
      }
      let primarySkill = parseSkill(skillDict)
      let source = job["source"] as? String ?? ""
      usedWriter = true
      var routedActual: [String]?
      if let voiceRequest = job["voice_request"] as? String, !voiceRequest.isEmpty {
        let distractors = (job["distractor_skills"] as? [[String: Any]] ?? []).map(parseSkill)
        let allSkills = [primarySkill] + distractors
        let route = try await writer.matchSkill(voiceRequest, in: allSkills)
        switch route {
        case .rewrite: routedActual = ["rewrite"]
        case .missing: routedActual = ["missing"]
        case .skills(let matches): routedActual = matches.map(\.name)
        }
      }
      let output = try await writer.runSkill(primarySkill, on: source)
      var out: [String: Any] = [
        "id": id,
        "type": "style_adapt",
        "track": track,
        "skill_name": primarySkill.name,
        "source": source,
        "output": output,
        "latency_s": now() - start,
      ]
      if let routedActual { out["routed_actual"] = routedActual }
      return out

    default:
      throw VoiceError("未知的 style_adapt track：\(track)")
    }
  }

  private static func runSentenceProbe(
    _ job: [String: Any], asr: SpeechEngine, writer: Writer,
    usedASR: inout Bool, usedWriter: inout Bool
  ) async throws -> [String: Any] {
    let start = now()
    let id = job["id"] as? String ?? ""
    let modeStr = job["mode"] as? String ?? "dictate"
    let terms = job["terms"] as? [String] ?? []

    let loaded = try await loadTranscript(
      from: job, textKey: "input", asr: asr, terms: terms, usedASR: &usedASR)
    let transcript = loaded.transcript
    usedWriter = true

    let output: String
    var usedWriterFlag = true
    switch modeStr {
    case "dictate", "translate":
      let voiceMode: VoiceMode = modeStr == "translate" ? .translate : .dictate
      let explicitHints = job["hints"] as? String
      let hints = explicitHints ?? (terms.isEmpty ? "" : "Preferred spellings: " + terms.joined(separator: ", "))
      let finished = try await writer.routedDraft(transcript, mode: voiceMode, hints: hints)
      output = finished.text
      usedWriterFlag = finished.usedWriter
    case "rewrite":
      let instruction = job["instruction"] as? String ?? ""
      output = try await writer.rewrite(transcript.text, instruction: instruction)
    case "skill":
      guard let skillDict = job["skill"] as? [String: Any] else {
        throw VoiceError("sentence_probe skill 模式缺少 skill 定义。")
      }
      output = try await writer.runSkill(parseSkill(skillDict), on: transcript.text)
    default:
      throw VoiceError("未知的 sentence_probe 模式：\(modeStr)")
    }

    return [
      "id": id,
      "type": "sentence_probe",
      "mode": modeStr,
      "raw": transcript.text,
      "output": output,
      "used_writer": usedWriterFlag,
      "asr_s": loaded.asrSeconds,
      "latency_s": now() - start,
    ]
  }
}
