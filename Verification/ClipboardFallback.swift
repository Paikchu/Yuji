// Standalone AppKit check. Also link Shortcut, Target, BottomPanel, Overlay, Personalization and Language.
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
    func waitForDismissal() async throws {
      let deadline = ContinuousClock.now + .seconds(4)
      while overlay.panel.isVisible && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(40))
      }
      try require(!overlay.panel.isVisible, "Speech bar did not dismiss after the completion animation")
    }
    func requireDeliveryReceipt(_ result: DraftDelivery, _ label: String) async throws {
      overlay.finish(result)
      try require(overlay.bar.accessibilityLabel() == label && overlay.panel.ignoresMouseEvents,
        "Wrong delivery receipt or mouse events intercepted")
      try await waitForDismissal()
    }

    let sample = "请检查 API 文档。\nPlease review the docs."
    overlay.show(.thinking)
    let fallback = try await DraftDelivery.deliver(sample, to: nil, clipboard: board)
    guard case .copied = fallback else { throw CocoaError(.fileWriteUnknown) }
    overlay.finish(fallback)
    try require(board.string(forType: .string) == sample, "Incomplete clipboard text")
    try require(
      overlay.panel.isVisible && overlay.bar.accessibilityLabel() == "已保留到剪贴板",
      "Missing status on the speech bar")
    try require(
      !overlay.panel.isKeyWindow && overlay.panel.ignoresMouseEvents,
      "The clipboard toast took focus or mouse input")
    try require(
      !NSApp.windows.contains { $0.isVisible && $0.title == "成稿" },
      "Result window opened automatically")
    try await waitForDismissal()
    try require(
      !overlay.panel.isVisible && board.string(forType: .string) == sample,
      "Toast did not expire or its expiry erased the clipboard")
    print("No input target: copied full text, transient nonactivating toast, no result window")

    let front = NSWorkspace.shared.frontmostApplication
    overlay.finish(.copied)
    try await Task.sleep(for: .milliseconds(100))
    overlay.show(.listening(.dictate))
    try await Task.sleep(for: .milliseconds(3000))
    try require(
      overlay.panel.isVisible && !overlay.panel.ignoresMouseEvents,
      "The previous toast interrupted the next recording")
    let voiceFrame = overlay.panel.frame
    guard let visible = overlay.panel.screen?.visibleFrame else { throw CocoaError(.fileReadUnknown) }
    try require(abs(voiceFrame.minY - visible.minY) <= 1 && abs(voiceFrame.midX - visible.midX) <= 1,
      "Recording panel moved away from bottom center")
    try require(overlay.bar.toolTip == "听写" && overlay.bar.accessibilityLabel()?.contains("听写") == true,
      "Dictation lost its accessible label")
    try require(!overlay.panel.isKeyWindow && NSWorkspace.shared.frontmostApplication == front,
      "Recording took focus from the editor")
    print("Visible screen", visible, "recording panel", voiceFrame)
    overlay.show(.listening(.translate))
    overlay.show(.thinking)
    try require(overlay.bar.accessibilityLabel() == "翻译中" && overlay.panel.ignoresMouseEvents,
      "Wrong translation status or processing panel intercepted clicks")

    overlay.show(.listening(.rewrite, hint: "说出技能或改写要求"))
    try require(overlay.bar.toolTip?.contains("改写要求") == true,
      "Missing voice command guidance")
    overlay.show(.rewriting)
    var chosen: String?
    overlay.choose([
      ("会议纪要", { chosen = "会议纪要" }),
      ("提取待办", { chosen = "提取待办" }),
    ])
    let choices = overlay.panel.contentView?.subviews.compactMap { $0 as? NSButton } ?? []
    try require(abs(overlay.panel.frame.minY - visible.minY - 18) <= 1
      && abs(overlay.panel.frame.midX - voiceFrame.midX) <= 1 && !overlay.panel.ignoresMouseEvents,
      "Skill choices were not aligned with the bar or lost input")
    try require(choices.map(\.title) == ["会议纪要", "提取待办"], "Missing skill candidates")
    choices.last?.performClick(nil)
    try require(chosen == "提取待办" && !overlay.panel.isKeyWindow, "Choice took focus or ran the wrong skill")
    overlay.show(.listening(.dictate, prompt: "提取待办 · 请说内容"))
    try require(overlay.panel.contentView === overlay.bar && overlay.panel.frame == voiceFrame
      && overlay.bar.accessibilityLabel()?.contains("提取待办") == true,
      "Selection did not restore the recording bar and skill name")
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

    if let flag = CommandLine.arguments.firstIndex(of: "--host-pid"),
      let raw = CommandLine.arguments.dropFirst(flag + 1).first, let pid = pid_t(raw),
      let host = NSRunningApplication(processIdentifier: pid), let url = host.bundleURL,
      ["local.yuji.paste-only", "local.yuji.acceptance"].contains(host.bundleIdentifier)
    {
      _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
      let deadline = ContinuousClock.now + .seconds(2)
      while NSWorkspace.shared.frontmostApplication?.processIdentifier != pid && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(30))
      }
      try require(NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, "Fixture did not activate")
    }

    if CommandLine.arguments.contains("--with-swallowed-rewrite") {
      guard let target = EditTarget.capture(), target.appID == "local.yuji.acceptance",
        target.initial == "原句需要修改", let field = target.element
      else { throw VoiceError("Focus the isolated rewrite fixture first") }
      var range = CFRange(location: 0, length: ("原句需要修改" as NSString).length)
      guard let value = AXValueCreate(.cfRange, &range),
        AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value) == .success,
        let app = NSRunningApplication(processIdentifier: target.pid),
        let selected = try await EditTarget.captureSelection(in: app), selected.target != nil
      else { throw VoiceError("Could not select the original sentence") }

      let board = NSPasteboard.general
      let savedVersion = board.changeCount
      let saved = (board.pasteboardItems ?? []).map { item in
        let copy = NSPasteboardItem()
        for type in item.types {
          if let data = item.data(forType: type) { copy.setData(data, forType: type) }
        }
        return copy
      }
      try require(board.changeCount == savedVersion, "Clipboard changed during fixture setup")
      var ownedVersion: Int?
      defer {
        if board.changeCount == ownedVersion {
          board.clearContents()
          if !saved.isEmpty { board.writeObjects(saved) }
        }
      }
      let original = "原句需要修改"
      let draft = "修改后的句子 👩🏽‍💻。"
      let same = try await DraftDelivery.deliver(original, replacing: selected)
      guard case .unchanged = same else { throw VoiceError("Unchanged rewrite was not reported") }
      try require(board.changeCount == savedVersion, "Unchanged rewrite edited the clipboard")
      let result = try await DraftDelivery.deliver(draft, replacing: selected)
      if board.string(forType: .string) == draft { ownedVersion = board.changeCount }
      guard case .unverifiedRewriteCopied = result else { throw VoiceError("Paste failure hid the result") }
      try require(board.string(forType: .string) == draft && EditTarget.capture()?.initial == original,
        "Clipboard does not hold the full rewrite, or the fixture did not swallow paste")
      overlay.finish(result)
      try require(overlay.bar.accessibilityLabel() == "已保留到剪贴板",
        "Missing unverified rewrite notice")
      print("Swallowed rewrite: original untouched, complete clipboard draft, visible notice")

      guard let skillSelection = try await EditTarget.captureSelection(in: app), skillSelection.target != nil
      else { throw VoiceError("Could not capture the selection for the skill") }
      let skillDraft = "English skill result"
      let skillResult = try await DraftDelivery.deliverSkill(
        skillDraft, to: nil, replacing: skillSelection, clipboardVersion: board.changeCount)
      if board.string(forType: .string) == skillDraft { ownedVersion = board.changeCount }
      guard case .copied = skillResult else { throw VoiceError("Rejected skill paste did not fall back") }
      try require(board.string(forType: .string) == skillDraft && EditTarget.capture()?.initial == original,
        "Rejected skill paste changed the editor or lost the result")
      print("Rejected skill paste: editor unchanged, skill result available on the clipboard")

      guard let pending = try await EditTarget.captureSelection(in: app), pending.target != nil
      else { throw VoiceError("Could not capture the next rewrite") }
      let detached = RewriteSelection(text: original, target: nil)
      let newerCopy = "用户在生成期间复制的内容"
      board.clearContents()
      board.setString(newerCopy, forType: .string)
      let newerVersion = board.changeCount
      ownedVersion = newerVersion
      for rewrite in [pending, detached] {
        let delivery = try await DraftDelivery.deliver(draft, replacing: rewrite)
        if board.string(forType: .string) == draft { ownedVersion = board.changeCount }
        guard case .clipboardChanged = delivery else { throw VoiceError("Newer copy was not preferred") }
        try require(board.changeCount == newerVersion && board.string(forType: .string) == newerCopy,
          "Delivery modified the newer copy")
        overlay.finish(delivery)
      }
      try require(EditTarget.capture()?.initial == original
        && overlay.bar.accessibilityLabel() == "剪贴板已更改，可在识别历史查看",
        "Rewrite altered the editor or omitted the history notice")
      let protectedSkill = try await DraftDelivery.deliverSkill(
        skillDraft, to: nil, replacing: nil, clipboardVersion: newerVersion - 1)
      guard case .clipboardChanged = protectedSkill else { throw VoiceError("Skill overwrote a newer copy") }
      try require(board.changeCount == newerVersion && board.string(forType: .string) == newerCopy,
        "A skill without an editor changed the newer copy")
      print("Copy during rewrite: newer clipboard and original preserved with or without a target")
    }

    if CommandLine.arguments.contains("--with-readonly-editor") {
      let result = try await DraftDelivery.deliver("只读备用稿", clipboard: board)
      guard case .copied = result else { throw VoiceError("Read-only control received a paste") }
      try require(board.string(forType: .string) == "只读备用稿", "Read-only fallback missing")
      print("Read-only native editor: copied only")
    }

    if CommandLine.arguments.contains("--with-paste-only-editor") {
      guard let target = EditTarget.capture(), target.appID == "local.yuji.paste-only",
        target.range == nil, target.initial == nil else {
        throw VoiceError("Focus a fresh PasteOnlyHost first")
      }
      func received() -> String? {
        guard let field = target.element else { return nil }
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(field, kAXHelpAttribute as CFString, &value)
        return value as? String
      }
      let text = "中文 👩🏽‍💻\nSecond line"
      let systemBoard = NSPasteboard.general
      let saved = (systemBoard.pasteboardItems ?? []).map { item in
        let copy = NSPasteboardItem()
        for type in item.types {
          if let data = item.data(forType: type) { copy.setData(data, forType: type) }
        }
        return copy
      }
      var ownedVersion: Int?
      defer {
        if systemBoard.changeCount == ownedVersion {
          systemBoard.clearContents()
          if !saved.isEmpty { systemBoard.writeObjects(saved) }
        }
      }
      let seed = NSPasteboardItem()
      seed.setString("原剪贴板", forType: .string)
      let image = NSImage(size: NSSize(width: 1, height: 1), flipped: false) { _ in
        NSColor.blue.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: 1, height: 1)).fill()
        return true
      }.tiffRepresentation!
      seed.setData(image, forType: .tiff)
      let extra = NSPasteboardItem()
      let bytes = Data([0, 42, 255])
      let custom = NSPasteboard.PasteboardType("local.yuji.test-binary")
      extra.setData(bytes, forType: custom)
      systemBoard.clearContents()
      systemBoard.writeObjects([seed, extra])
      ownedVersion = systemBoard.changeCount
      overlay.show(.thinking)
      let first = Task { @MainActor in try await DraftDelivery.deliver(text) }
      let deadline = ContinuousClock.now + .seconds(2)
      while systemBoard.string(forType: .string) != text && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
      }
      let second = try await DraftDelivery.deliver("下一句")
      let result = try await first.value
      ownedVersion = systemBoard.changeCount
      guard case .pasteRequested = result, case .pasteRequested = second else {
        throw VoiceError("Expected two dispatched pastes")
      }
      try await requireDeliveryReceipt(result, "已发送粘贴请求")
      try require(received() == text + "下一句", "Drafts not delivered once in order")
      let restored = systemBoard.pasteboardItems ?? []
      try require(restored.count == 2 && restored[0].string(forType: .string) == "原剪贴板"
        && restored[0].data(forType: .tiff) == image && restored[1].data(forType: custom) == bytes, "Multi-item clipboard not restored")
      let unverifiableDraft = "Skill on paste-only editor"
      guard let pasteOnlyTarget = EditTarget.capture() else { throw VoiceError("Missing paste-only target") }
      let unverifiable = try await DraftDelivery.deliverSkill(
        unverifiableDraft, to: pasteOnlyTarget, replacing: nil, clipboardVersion: systemBoard.changeCount)
      ownedVersion = systemBoard.changeCount
      guard case .unverifiedSkillPaste = unverifiable else { throw VoiceError("Unverifiable paste was treated as failure") }
      try require(received() == text + "下一句" + unverifiableDraft
        && systemBoard.string(forType: .string) == "原剪贴板",
        "Unverifiable skill did not paste once or did not restore the clipboard")

      let pending = Task { @MainActor in try await DraftDelivery.deliver("第三句") }
      let until = ContinuousClock.now + .seconds(2)
      while received() != text + "下一句" + unverifiableDraft + "第三句" && ContinuousClock.now < until {
        try await Task.sleep(for: .milliseconds(15))
      }
      systemBoard.clearContents()
      systemBoard.setString("用户的新复制", forType: .string)
      ownedVersion = systemBoard.changeCount
      pending.cancel()
      _ = try? await pending.value
      try require(systemBoard.string(forType: .string) == "用户的新复制", "User copy was overwritten")
      print("No caret or Paste menu: ordered drafts, full clipboard restored, user copy wins")

      if let index = CommandLine.arguments.firstIndex(of: "--switch-to"),
        let path = CommandLine.arguments.dropFirst(index + 1).first {
        let first = Task { @MainActor in try await DraftDelivery.deliver("切换前", clipboard: board) }
        let deadline = ContinuousClock.now + .seconds(2)
        while received()?.hasSuffix("切换前") != true && ContinuousClock.now < deadline {
          try await Task.sleep(for: .milliseconds(10))
        }
        try require(received()?.hasSuffix("切换前") == true, "Missing draft before switching")
        let queued = Task { @MainActor in try await DraftDelivery.deliver("原位置已变化", clipboard: board) }
        await Task.yield()
        let application = try await NSWorkspace.shared.openApplication(
          at: URL(fileURLWithPath: path), configuration: .init())
        defer { application.terminate() }
        _ = try await first.value
        guard case .copied = try await queued.value, board.string(forType: .string) == "原位置已变化",
          let current = EditTarget.capture(), current.pid == application.processIdentifier,
          current.initial == "" else { throw VoiceError("Queued paste changed its destination") }
        guard case .inserted = try await DraftDelivery.deliver("新光标", clipboard: board),
          EditTarget.capture()?.initial == "新光标" else { throw VoiceError("Missed the new front editor") }
        ownedVersion = systemBoard.changeCount
        print("Focus switch: queued paste copied only, next finished draft went to the new app")
      }
    }

    if CommandLine.arguments.contains("--with-editor") {
      guard let t = EditTarget.capture(), t.appID == "local.yuji.acceptance", t.initial == "" else {
        throw NSError(
          domain: "ClipboardFallbackCheck", code: 2,
          userInfo: [NSLocalizedDescriptionKey: "Focus the isolated AcceptanceHost editor first"])
      }
      func clipboardData() -> [[String: Data]] {
        (NSPasteboard.general.pasteboardItems ?? []).map { item in
          Dictionary(uniqueKeysWithValues: item.types.compactMap { t in item.data(forType: t).map { (t.rawValue, $0) } })
        }
      }
      let original = clipboardData()
      overlay.show(.thinking)
      let success = try await DraftDelivery.deliver("Original editor text", clipboard: board)
      guard case .inserted = success else { throw VoiceError("First native draft was not inserted") }
      try await requireDeliveryReceipt(success, "整理完成")
      try require(
        board.string(forType: .string) == sample
          && clipboardData() == original,
        "Successful native insertion replaced a clipboard")
      let next = try await DraftDelivery.deliver(" followed by a draft", clipboard: board)
      guard case .inserted = next else { throw VoiceError("Second native draft was not inserted") }
      overlay.finish(next)
      try require(
        board.string(forType: .string) == sample
          && clipboardData() == original,
        "Delivery after a text change replaced a clipboard")
      try require(
        EditTarget.capture()?.initial == "Original editor text followed by a draft",
        "Delivery did not use the current caret")
      guard let skillTarget = EditTarget.capture() else { throw VoiceError("Missing native skill target") }
      let skill = try await DraftDelivery.deliverSkill(
        " + skill", to: skillTarget, replacing: nil, clipboardVersion: NSPasteboard.general.changeCount)
      guard case .inserted = skill else { throw VoiceError("Skill did not paste into the live editor") }
      try require(EditTarget.capture()?.initial == "Original editor text followed by a draft + skill"
        && clipboardData() == original, "Successful skill failed to restore the original clipboard")
      print("Both verified drafts used the current caret and restored the clipboard")
    }
  }
}
