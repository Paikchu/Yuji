import AVFoundation
import AppKit
import MLX

struct Evaluation {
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
      let transcript = try await readRecording(samples, using: asr, terms: terms)
      let mid = now()
      let mode = VoiceMode(rawValue: entry["mode"] as? String ?? "dictate") ?? .dictate
      let result: String
      if transcript.text.isEmpty || entry["rawOnly"] as? Bool == true {
        result = transcript.text
      } else if mode == .rewrite {
        guard let source = entry["source"] as? String, !source.isEmpty else {
          throw VoiceError("改写需要清单中的 source 原文。")
        }
        result = try await writer.rewrite(source, instruction: transcript.text)
      } else {
        result = try await writer.write(transcript, mode: mode,
          hints: terms.isEmpty ? "" : "Preferred spellings: " + terms.joined(separator: ", "))
      }
      let rec: [String: Any] = [
        "file": file, "tag": entry["tag"] ?? "", "mode": mode.rawValue, "lang": transcript.language,
        "raw": transcript.text, "text": result, "asr_s": mid - start, "total_s": now() - start,
        "audio_s": Double(samples.count) / Double(AudioStream.sampleRate),
      ]
      let json = try JSONSerialization.data(withJSONObject: rec, options: [.sortedKeys])
      FileHandle.standardOutput.write(json)
      FileHandle.standardOutput.write(Data([10]))
    }
    await asr.releaseModels()
    await writer.releaseModels()
  }
}

// Replay the same chunking used by the recording timer, without waiting for the microphone.
private func readRecording(_ samples: [Float], using speech: SpeechEngine, terms: [String]) async throws -> Transcript {
  let stream = AudioStream()
  let blockSize = AudioStream.sampleRate / 10
  var parts: [Transcript] = []
  func recognize(_ audio: [Float]) async throws {
    let transcript = try await speech.read(audio, terms: terms)
    if !transcript.text.isEmpty { parts.append(transcript) }
  }
  for start in stride(from: 0, to: samples.count, by: blockSize) {
    let end = min(start + blockSize, samples.count)
    samples[start..<end].withUnsafeBufferPointer { stream.append($0) }
    if end < samples.count, let audio = stream.chunk(final: false) { try await recognize(audio) }
  }
  if let tail = stream.chunk(final: true) { try await recognize(tail) }
  return parts.isEmpty ? Transcript(text: "", language: "") : try Transcript.joined(parts)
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
    overlay.show(.listening(.dictate))
    CATransaction.flush()
    let info = "\(overlay.panel.windowNumber)\n"
    try? info.write(
      to: directory.appendingPathComponent("window.txt"), atomically: true, encoding: .utf8)
    var frames: [Double] = []
    var phase = 0
    let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [self] timer in
      MainActor.assumeIsolated {
        let elapsed = now() - start
        frames.append(elapsed)
        let offset = Int(max(0, elapsed - 1.1) * 16000)
        var sum: Float = 0
        if elapsed > 1.1 && offset + 256 < audio.count {
          for v in audio[offset..<offset + 256] { sum += v * v }
        }
        overlay.bar.meter(max(0, min(1, (20 * log10(max(0.00001, sqrt(sum / 256))) + 55) / 46)))
        switch phase {
        case 0 where elapsed > 0.7:
          save("idle")
          phase += 1
        case 1 where elapsed > 2.7:
          save("speaking")
          phase += 1
        case 2 where elapsed > 3.7:
          overlay.show(.listening(.translate))
          phase += 1
        case 3 where elapsed > 4.2:
          save("translate")
          phase += 1
        case 4 where elapsed > 4.7:
          overlay.show(.thinking)
          phase += 1
        case 5 where elapsed > 5.1:
          save("processing")
          phase += 1
        case 6 where elapsed > 5.5:
          overlay.hide()
          phase += 1
        case 7 where elapsed > 6:
          timer.invalidate()
          try? JSONSerialization.data(withJSONObject: frames).write(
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
          terms: Array(skills.prefix(12).map(\.name))).text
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
