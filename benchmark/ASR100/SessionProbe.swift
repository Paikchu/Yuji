// Appended to the pinned release's Session.swift inside the benchmark build.
@MainActor enum SessionProbe {
  static var hostPID: pid_t = 0
  static var rawTime = 0.0, draftTime = 0.0
  static var raw = "", draft = "", delivery = "", failure = ""
  static let fallback = NSPasteboard(name: .init("local.yuji.asr100." + UUID().uuidString))
  static func record(_ outcome: DraftDelivery) {
    switch outcome {
    case .inserted: delivery = "inserted"
    case .pasteRequested: delivery = "paste_requested"
    case .copied: delivery = "copied"
    case .copyFailed: delivery = "copy_failed"
    case .clipboardChanged: delivery = "clipboard_changed"
    // Earlier releases have no partial-paste case. Keep the same readback probe usable there.
    default: delivery = String(describing: outcome) == "partiallyPasted" ? "partially_pasted" : "unknown"
    }
  }
}

extension VoiceApp {
  @MainActor func benchmark(_ manifest: URL, host: NSRunningApplication, database: URL) async throws {
    struct Trial: Decodable { let tag: String; let file: String }
    lexicon = Lexicon(at: database)
    SessionProbe.hostPID = host.processIdentifier
    let inputs = try JSONDecoder().decode([Trial].self, from: Data(contentsOf: manifest))
    for (index, input) in inputs.enumerated() {
      // Select our own editor before the trial clock starts. A focus loss during
      // the recording still counts as the actual delivery outcome.
      if EditTarget.capture()?.pid != host.processIdentifier {
        host.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        for _ in 0..<20 {
          if EditTarget.capture()?.pid == host.processIdentifier { break }
          try await Task.sleep(for: .milliseconds(50))
        }
      }
      guard let initial = EditTarget.capture(), initial.pid == host.processIdentifier,
        let before = initial.initial, let selection = initial.range
      else { throw VoiceError("专用验收输入框未聚焦，已停止复放。") }
      SessionProbe.rawTime = 0
      SessionProbe.draftTime = 0
      SessionProbe.raw = ""
      SessionProbe.draft = ""
      SessionProbe.delivery = ""
      SessionProbe.failure = ""
      let audio = try Microphone.file(URL(fileURLWithPath: input.file))
      startCapture(.voice(.dictate), in: host)
      guard let capture = active else { throw VoiceError("未开始录音会话") }
      let start = now()
      for offset in stride(from: 0, to: audio.count, by: 320) {
        let end = min(offset + 320, audio.count)
        let delay = Double(end) / 16000 - (now() - start)
        if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
        audio[offset..<end].withUnsafeBufferPointer { capture.stream.append($0) }
      }
      let stop = now()
      finish()
      await renderTask?.value
      let field = EditTarget.capture(in: host)
      let expected = (before as NSString).replacingCharacters(in: selection, with: SessionProbe.draft)
      let attemptedPaste = ["inserted", "paste_requested"].contains(SessionProbe.delivery)
      let confirmed = attemptedPaste && !SessionProbe.draft.isEmpty && field?.initial == expected
      let readback = now()
      var result: [String: Any] = [
        "id": input.tag, "order": index+1, "audio_s": Double(audio.count)/16000,
        "replayed_s": stop-start, "stop_uptime_s": stop, "field_confirmed": confirmed,
        "readback_uptime_s": readback, "delivery": SessionProbe.delivery,
        "raw": SessionProbe.raw, "text": SessionProbe.draft, "failure": SessionProbe.failure,
      ]
      if SessionProbe.rawTime > 0 { result["raw_uptime_s"] = SessionProbe.rawTime }
      if SessionProbe.draftTime > 0 { result["draft_uptime_s"] = SessionProbe.draftTime }
      if confirmed { result["stop_to_field_s"] = readback-stop }
      let line = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
      FileHandle.standardOutput.write(line)
      FileHandle.standardOutput.write(Data([10]))
    }
  }
}
