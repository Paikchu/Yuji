// Standalone AppKit check. Also link Shortcut, Target, Overlay, Personalization and Language.
// The recording HUD only needs these two engine inputs; no model is loaded.
import AppKit
import Darwin

struct VoiceError: Error {
  let message: String
  init(_ message: String) { self.message = message }
}

let now = { ProcessInfo.processInfo.systemUptime }

@main struct ClipboardFallbackCheck {
  @MainActor static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
      do {
        try await check()
        print("PASS")
        exit(0)
      } catch {
        fputs("\(error)\n", stderr)
        exit(1)
      }
    }
    app.run()
  }

  @MainActor static func check() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let overlay = VoiceOverlay()
    defer { overlay.panel.orderOut(nil) }
    func require(_ condition: Bool, _ message: String) throws {
      if !condition {
        throw NSError(
          domain: "ClipboardFallbackCheck", code: 1,
          userInfo: [NSLocalizedDescriptionKey: message])
      }
    }

    let sample = "请检查 API 文档。\nPlease review the docs."
    overlay.show(.thinking)
    let fallback = try await DraftDelivery.deliver(sample, to: nil, clipboard: board)
    guard case .copied = fallback else { throw CocoaError(.fileWriteUnknown) }
    overlay.finish(fallback)
    try require(board.string(forType: .string) == sample, "Incomplete clipboard text")
    try require(
      overlay.panel.isVisible && overlay.bar.accessibilityLabel() == "成稿已复制到剪贴板",
      "Missing status on the speech bar")
    try require(
      !overlay.panel.isKeyWindow && overlay.panel.ignoresMouseEvents,
      "The clipboard toast took focus or mouse input")
    try require(
      !NSApp.windows.contains { $0.isVisible && $0.title == "成稿" },
      "Result window opened automatically")
    try await Task.sleep(for: .milliseconds(2350))
    try require(
      !overlay.panel.isVisible && board.string(forType: .string) == sample,
      "Toast did not expire or its expiry erased the clipboard")
    print("No input target: copied full text, transient nonactivating toast, no result window")

    overlay.finish(.copied)
    try await Task.sleep(for: .milliseconds(100))
    overlay.show(.listening(.dictate))
    try await Task.sleep(for: .milliseconds(2200))
    try require(
      overlay.panel.isVisible && !overlay.panel.ignoresMouseEvents,
      "The previous toast interrupted the next recording")
    overlay.hide()

    overlay.show(.rewriting)
    var chosen: String?
    overlay.choose([
      ("会议纪要", { chosen = "会议纪要" }),
      ("提取待办", { chosen = "提取待办" }),
    ])
    let choices = overlay.panel.contentView?.subviews.compactMap { $0 as? NSButton } ?? []
    try require(choices.map(\.title) == ["会议纪要", "提取待办"], "Missing skill candidates")
    choices.last?.performClick(nil)
    try require(chosen == "提取待办" && !overlay.panel.isKeyWindow, "Choice took focus or ran the wrong skill")
    overlay.show(.listening(.dictate, prompt: "提取待办 · 请说内容"))
    try require(overlay.panel.contentView === overlay.bar, "Selection did not restore the recording bar")
    overlay.hide()

    let cancelled = Task { @MainActor in
      try await DraftDelivery.deliver("cancelled", to: nil, clipboard: board)
    }
    cancelled.cancel()
    do {
      _ = try await cancelled.value
      try require(false, "Cancellation was ignored")
    } catch is CancellationError {}
    try require(
      board.string(forType: .string) == sample, "Cancelled recording changed the clipboard")

    if CommandLine.arguments.contains("--with-editor") {
      guard let t = EditTarget.capture(), t.appID == "local.yuji.acceptance", t.initial == "" else {
        throw NSError(
          domain: "ClipboardFallbackCheck", code: 2,
          userInfo: [NSLocalizedDescriptionKey: "Focus the isolated AcceptanceHost editor first"])
      }
      let systemChangeCount = NSPasteboard.general.changeCount
      let success = try await DraftDelivery.deliver("Original editor text", clipboard: board)
      guard case .inserted = success else { throw CocoaError(.fileWriteUnknown) }
      overlay.finish(success)
      try require(
        board.string(forType: .string) == sample
          && NSPasteboard.general.changeCount == systemChangeCount,
        "Successful native insertion replaced a clipboard")
      let next = try await DraftDelivery.deliver(" followed by a draft", clipboard: board)
      guard case .inserted = next else { throw CocoaError(.fileWriteUnknown) }
      overlay.finish(next)
      try require(
        board.string(forType: .string) == sample
          && NSPasteboard.general.changeCount == systemChangeCount,
        "Delivery after a text change replaced a clipboard")
      try require(
        EditTarget.capture()?.initial == "Original editor text followed by a draft",
        "Delivery did not use the current caret")
      print("Both drafts used the current caret without copying")
    }
  }
}
