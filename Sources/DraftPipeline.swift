import Foundation

enum SegmentBoundary {
  private static let retractionMarkers = [
    "不对", "不是", "说错", "改成", "改到", "换成", "换到", "等等", "我的意思", "其实", "重说", "重新说",
    "修正", "actually", "i mean", "wait", "sorry", "make that", "no,", "correction",
  ]
  private static let enumerationStarters = ["第一", "一是", "首先", "1.", "1、"]
  private static let enumerationContinuations = [
    "第二", "第三", "第四", "二是", "三是", "其次", "再者", "最后", "另外",
  ]
  private static let terminalClosingChars: Set<Character> = ["。", "！", "？", ".", "!", "?", "\"", "”", "」"]
  private static let sentenceEndChars: Set<Character> = ["。", "！", "？", ".", "!", "?"]
  private static let segmentEndPunctuation: Set<Character> = [
    "。", "！", "？", ".", "!", "?", ":", "：", "；", ";", "”", "」", "\n",
  ]

  static func containsRetraction(_ text: String) -> Bool {
    let folded = text.lowercased()
    return retractionMarkers.contains { folded.contains($0) }
  }

  static func canCommit(head: String, next: String) -> Bool {
    let trimmedHead = head.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedNext = next.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedHead.isEmpty, !trimmedNext.isEmpty else { return false }
    guard trimmedHead.count >= 24, let last = trimmedHead.last, terminalClosingChars.contains(last)
    else { return false }

    let nextPrefix = String(trimmedNext.prefix(14)).lowercased()
    if containsRetraction(trimmedNext) { return false }

    if enumerationStarters.contains(where: { trimmedHead.contains($0) })
      || enumerationContinuations.contains(where: { nextPrefix.contains($0) })
    {
      return false
    }

    let headCore = String(
      trimmedHead.reversed().drop(while: { terminalClosingChars.contains($0) || $0.isWhitespace })
        .reversed())
    let nextCore = String(trimmedNext.drop(while: { $0.isWhitespace }))
    for n in 2...4 where headCore.count >= n && nextCore.count >= n {
      if headCore.suffix(n).lowercased() == nextCore.prefix(n).lowercased() {
        return false
      }
    }
    return true
  }

  static func lastSentence(of text: String) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    let sentences = trimmed.split(whereSeparator: { sentenceEndChars.contains($0) || $0 == "\n" })
      .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    let last = sentences.last ?? trimmed
    if last.count <= 80 { return last }
    return String(last.suffix(80))
  }

  static func joinDrafts(_ parts: [String]) -> String {
    let cleaned = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter {
      !$0.isEmpty
    }
    guard !cleaned.isEmpty else { return "" }
    if cleaned.count == 1 { return cleaned[0] }

    var pieces: [String] = []
    for i in 0..<cleaned.count {
      var part = cleaned[i]
      if i < cleaned.count - 1, let last = part.last, !segmentEndPunctuation.contains(last) {
        let hasCJK = part.unicodeScalars.contains {
          (0x3400...0x9fff).contains($0.value) || (0x3000...0x303f).contains($0.value)
        }
        part.append(hasCJK || !last.isASCII ? "。" : ".")
      }
      pieces.append(part)
    }

    var out = pieces[0]
    for next in pieces.dropFirst() {
      if let a = out.last, let b = next.first {
        let chineseJoin: Set<Character> = ["。", "！", "？", "：", "；", "」", "”", "\n"]
        if chineseJoin.contains(a) || !a.isASCII || !b.isASCII {
          // Join seamlessly after Chinese sentence punctuation or across CJK boundary.
          out += next
        } else {
          out += " " + next
        }
      } else {
        out += next
      }
    }
    return out
  }
}

actor SegmentDraftPipeline {
  private let writer: Writer
  private let mode: VoiceMode
  private let hintsProvider: @Sendable (String) -> String
  private var rawParts: [Transcript] = []
  private var pendingParts: [Transcript] = []
  private var committedTasks: [Task<String, Error>] = []
  private var needsWholeUtterance = false
  private var cancelled = false

  init(
    writer: Writer, mode: VoiceMode, hintsProvider: @escaping @Sendable (String) -> String
  ) {
    self.writer = writer
    self.mode = mode
    self.hintsProvider = hintsProvider
  }

  func append(_ part: Transcript) {
    guard !cancelled, !part.text.isEmpty else { return }
    rawParts.append(part)
    if !committedTasks.isEmpty, SegmentBoundary.containsRetraction(part.text) {
      // A late correction can refer to a value in an earlier, speculative draft.
      for task in committedTasks { task.cancel() }
      committedTasks.removeAll()
      pendingParts.removeAll()
      needsWholeUtterance = true
    }
    guard !needsWholeUtterance else { return }
    pendingParts.append(part)
    guard mode == .dictate, pendingParts.count >= 2 else { return }

    let headParts = Array(pendingParts.dropLast())
    let nextPart = pendingParts[pendingParts.count - 1]
    let headText = headParts.map(\.text).joined(separator: " ")
    guard SegmentBoundary.canCommit(head: headText, next: nextPart.text),
      let headTranscript = try? Transcript.joined(headParts)
    else { return }

    pendingParts = [nextPart]
    let prevTask = committedTasks.last
    let writer = self.writer
    let mode = self.mode
    let hints = self.hintsProvider(headTranscript.text)
    let task = Task<String, Error> {
      _ = try await prevTask?.value
      try Task.checkCancellation()
      return try await writer.writeSegment(
        headTranscript, mode: mode, hints: hints, priority: .background)
    }
    committedTasks.append(task)
  }

  func finish() async throws -> (raw: Transcript, draft: String, tailWriterSeconds: Double, usedWriter: Bool) {
    try Task.checkCancellation()
    if cancelled { throw CancellationError() }
    let raw = try Transcript.joined(rawParts)
    let tailStart = now()
    if needsWholeUtterance {
      let text = try await writer.writeSegment(raw, mode: mode, hints: hintsProvider(raw.text), priority: .high)
      return (raw, text, now() - tailStart, true)
    }
    // Only bypass the Writer when the router can see the complete utterance.
    if committedTasks.isEmpty {
      let result = try await writer.routedDraft(raw, mode: mode, hints: hintsProvider(raw.text))
      return (raw, result.text, now() - tailStart, result.usedWriter)
    }
    var drafts: [String] = []
    for task in committedTasks {
      try Task.checkCancellation()
      drafts.append(try await task.value)
    }
    if !pendingParts.isEmpty {
      let tailTranscript = try Transcript.joined(pendingParts)
      let tailDraft = try await writer.writeSegment(
        tailTranscript, mode: mode,
        hints: hintsProvider(tailTranscript.text), priority: .high)
      drafts.append(tailDraft)
    }
    return (raw, SegmentBoundary.joinDrafts(drafts), now() - tailStart, true)
  }

  func cancel() {
    cancelled = true
    for task in committedTasks { task.cancel() }
    committedTasks.removeAll()
  }
}
