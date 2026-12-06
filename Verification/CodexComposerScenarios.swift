import AppKit

@main struct Scenarios {
  @MainActor static func main() async throws {
    let appID = "com.openai.codex"
    func fresh() -> EditTarget? {
      guard let t = EditTarget.capture(), t.appID == appID else { return nil }
      return t
    }
    func tap(_ code: CGKeyCode, _ flags: CGEventFlags = [], _ t: EditTarget) {
      for down in [true, false] {
        let e = CGEvent(
          keyboardEventSource: CGEventSource(stateID: .combinedSessionState), virtualKey: code,
          keyDown: down)
        e?.flags = flags
        e?.postToPid(t.pid)
      }
    }
    func waitFor(_ predicate: () -> Bool) async -> Bool {
      for _ in 0..<65 {
        if predicate() { return true }
        try? await Task.sleep(for: .milliseconds(12))
      }
      return predicate()
    }
    guard let empty = fresh(), empty.initial == "", empty.range == NSRange(location: 0, length: 0)
    else {
      print("Skipped: the live composer has a draft or no caret")
      exit(2)
    }
    func inserted(_ text: String, to target: EditTarget) async throws -> Bool {
      let clipboard = NSPasteboard.withUniqueName()
      defer { clipboard.releaseGlobally() }
      let delivery = try await DraftDelivery.deliver(text, to: target, clipboard: clipboard)
      if case .inserted = delivery { return true }
      return false
    }
    var passed = [String: Bool]()
    let long =
      (1...320).map {
        "第\($0)段。请核对 API v1.0.5、段落换行与 👩🏽‍💻 的完整性。\n\n"
      }.joined() + "【语记长稿末尾校验】"
    passed["longDraft"] = try await inserted(long, to: empty) && fresh()?.initial == long
    guard let longField = fresh(), longField.initial == long else {
      print(passed)
      exit(4)
    }
    tap(0, .maskCommand, longField)
    guard
      await waitFor({
        fresh()?.initial == long && fresh()?.range == NSRange(location: 0, length: long.utf16.count)
      })
    else { exit(5) }
    tap(51, [], longField)
    guard await waitFor({ fresh()?.initial == "" }), let empty = fresh() else { exit(6) }
    passed["empty"] = try await inserted("AC", to: empty)
    guard let field = fresh(), field.initial == "AC" else {
      print(passed)
      exit(3)
    }
    tap(123, [], field)
    _ = await waitFor { fresh()?.range == NSRange(location: 1, length: 0) }
    if let mid = fresh(), mid.initial == "AC", mid.range == NSRange(location: 1, length: 0) {
      passed["middle"] = try await inserted("B", to: mid)
    }
    if let abc = fresh(), abc.initial == "ABC", abc.range == NSRange(location: 2, length: 0) {
      tap(123, .maskShift, abc)
      _ = await waitFor { fresh()?.range == NSRange(location: 1, length: 1) }
      if let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == appID,
        let selection = try await EditTarget.captureSelection(in: app), selection.text == "B",
        case .inserted = try await DraftDelivery.deliver("语记\n验证", replacing: selection)
      {
        passed["replaceSelection"] = fresh()?.initial == "A语记\n验证C"
      }
    }
    if let last = fresh(), let value = last.initial, ["AC", "ABC", "A语记\n验证C"].contains(value) {
      tap(0, .maskCommand, last)
      let selected = await waitFor {
        fresh()?.initial == value
          && fresh()?.range == NSRange(location: 0, length: value.utf16.count)
      }
      if selected {
        tap(51, [], last)
        passed["draftRestored"] = await waitFor {
          fresh()?.initial == "" && fresh()?.range == NSRange(location: 0, length: 0)
        }
      }
    }
    print(passed)
    if passed.count != 5 || passed.values.contains(false) { exit(1) }
  }
}
