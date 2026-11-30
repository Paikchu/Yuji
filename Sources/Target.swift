import AppKit
import ApplicationServices

private func attr(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
  var value: CFTypeRef?
  return AXUIElementCopyAttributeValue(e, key as CFString, &value) == .success ? value : nil
}
private func elementAttr(_ e: AXUIElement, _ key: String) -> AXUIElement? {
  guard let v = attr(e, key), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
  return (v as! AXUIElement)
}
private func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
  var writable: DarwinBoolean = false
  return AXUIElementIsAttributeSettable(element, attribute as CFString, &writable) == .success
    && writable.boolValue
}

private func sendEditorShortcut(_ key: CGKeyCode, to pid: pid_t) {
  let source = CGEventSource(stateID: .combinedSessionState)
  for down in [true, false] {
    let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
    event?.setIntegerValueField(.eventSourceUserData, value: editorShortcutEvent)
    event?.flags = .maskCommand
    event?.postToPid(pid)
  }
}

private func selection(_ e: AXUIElement) -> NSRange? {
  guard let v = attr(e, kAXSelectedTextRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID() else {
    return nil
  }
  var r = CFRange()
  guard AXValueGetValue(v as! AXValue, .cfRange, &r), r.location >= 0, r.length >= 0 else {
    return nil
  }
  return NSRange(location: r.location, length: r.length)
}
private func rect(_ e: AXUIElement) -> CGRect? {
  guard let p = attr(e, kAXPositionAttribute), let s = attr(e, kAXSizeAttribute),
    CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID()
  else { return nil }
  var origin = CGPoint.zero
  var size = CGSize.zero
  guard AXValueGetValue(p as! AXValue, .cgPoint, &origin),
    AXValueGetValue(s as! AXValue, .cgSize, &size), size.width > 0, size.height > 0
  else { return nil }
  return CGRect(origin: origin, size: size)
}
private func webEditor(_ e: AXUIElement, _ appID: String) -> Bool {
  if appID == "com.openai.codex" || attr(e, "ChromeAXNodeId") != nil { return true }
  var node: AXUIElement? = e
  var seen = Set<CFHashCode>()
  while let current = node, seen.insert(CFHash(current)).inserted {
    switch attr(current, kAXRoleAttribute) as? String {
    case "AXWebArea": return true
    case "AXWindow", "AXApplication": return false
    default: node = elementAttr(current, kAXParentAttribute)
    }
  }
  return false
}

// Only the active paste owns restoration. A quick second paste inherits the real
// clipboard backup, and a user-initiated clipboard change always takes precedence.
@MainActor private final class PasteLease {
  typealias Backup = [[(NSPasteboard.PasteboardType, Data)]]
  private static var active: PasteLease?
  private let saved: Backup
  private let version: Int
  init(_ text: String) {
    let board = NSPasteboard.general
    if let previous = Self.active, board.changeCount == previous.version {
      saved = previous.saved
    } else {
      saved = Self.backup(board)
    }
    board.clearContents()
    board.setString(text, forType: .string)
    version = board.changeCount
    Self.active = self
  }
  func restore() {
    guard Self.active === self else { return }
    Self.active = nil
    let board = NSPasteboard.general
    guard board.changeCount == version else { return }
    Self.restore(saved, to: board)
  }

  static func backup(_ board: NSPasteboard) -> Backup {
    (board.pasteboardItems ?? []).map { item in
      item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
    }
  }

  static func restore(_ saved: Backup, to board: NSPasteboard) {
    board.clearContents()
    let items = saved.map { entries in
      let item = NSPasteboardItem()
      for (t, d) in entries { item.setData(d, forType: t) }
      return item
    }
    if !items.isEmpty { board.writeObjects(items) }
  }

  static func finishPaste() { active?.restore() }
}

@MainActor final class RewriteSelection {
  let text: String
  private(set) var target: EditTarget?
  private var observer: AXObserver?
  private var activation: NSObjectProtocol?

  init(text: String, target: EditTarget?) {
    self.text = text
    self.target = target
    guard let target, let editor = target.element else { return }
    activation = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] event in
      let app = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      MainActor.assumeIsolated {
        if app?.processIdentifier != target.pid { self?.target = nil }
      }
    }
    let root = AXUIElementCreateApplication(target.pid)
    let result = AXObserverCreate(target.pid, { _, _, _, context in
      guard let context else { return }
      MainActor.assumeIsolated {
        let selection = Unmanaged<RewriteSelection>.fromOpaque(context).takeUnretainedValue()
        if selection.target?.selectionIsCurrent() == false { selection.target = nil }
      }
    }, &observer)
    guard result == .success, let observer else { return }
    let context = Unmanaged.passUnretained(self).toOpaque()
    for name in [kAXFocusedUIElementChangedNotification, kAXFocusedWindowChangedNotification] {
      AXObserverAddNotification(observer, root, name as CFString, context)
    }
    for name in [kAXSelectedTextChangedNotification, kAXValueChangedNotification] {
      AXObserverAddNotification(observer, editor, name as CFString, context)
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
  }

  deinit {
    if let observer {
      CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }
    if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
  }
}

enum DraftDelivery {
  case inserted(EditTarget)
  case copied
  case copyFailed

  @MainActor static func deliver(
    _ text: String, clipboard: NSPasteboard = .general
  ) async throws -> Self {
    try Task.checkCancellation()
    let target = try await EditTarget.captureForDelivery()
    return try await deliver(text, to: target, clipboard: clipboard)
  }

  @MainActor static func deliver(
    _ text: String, to target: EditTarget?, replacing selection: String? = nil,
    clipboard: NSPasteboard = .general
  ) async throws -> Self {
    try Task.checkCancellation()
    if let target, await target.insert(text, replacing: selection) { return .inserted(target) }
    // insert() has released its temporary clipboard transaction by this point.
    try Task.checkCancellation()
    clipboard.clearContents()
    return clipboard.setString(text, forType: .string) ? .copied : .copyFailed
  }
}

struct EditTarget {
  let pid: pid_t
  let appID: String
  let element: AXUIElement?
  let range: NSRange?
  let initial: String?
  private let window: AXUIElement?
  private let frame: CGRect?
  private let chromiumNode: NSNumber?
  private let usesPaste: Bool
  private let isCodexComposer: Bool

  @MainActor static func captureSelection(in app: NSRunningApplication) async throws
    -> RewriteSelection?
  {
    guard AXIsProcessTrusted(), app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
      NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    else { return nil }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 0.15)
    let focus = elementAttr(root, kAXFocusedUIElementAttribute)
    if let focus, attr(focus, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole {
      return nil
    }
    let target = focus.flatMap { capture($0, in: app, root: root) }
    let selectable = target?.element ?? focus
    let editable = target?.isEditable == true
    let rangeText = target?.textInRange
    let selected = selectable.flatMap { attr($0, kAXSelectedTextAttribute) as? String }
    if let text = selected.flatMap({ $0.isEmpty ? nil : $0 }) ?? rangeText {
      return RewriteSelection(text: text, target: editable && rangeText == text ? target : nil)
    }
    if editable && target?.range?.length == 0 { return nil }

    // Some document views expose Copy without exposing selected text to AX.
    PasteLease.finishPaste()
    let board = NSPasteboard.general
    let version = board.changeCount
    let saved = PasteLease.backup(board)
    guard board.changeCount == version else { return nil }
    try Task.checkCancellation()
    // Once Copy is dispatched, finish the clipboard transaction even if the session is cancelled.
    let text = await Task { @MainActor () -> String? in
      sendEditorShortcut(8, to: app.processIdentifier)
      let deadline = ContinuousClock.now + .milliseconds(350)
      repeat {
        let copiedVersion = board.changeCount
        if copiedVersion != version {
          let text = board.string(forType: .string)
          guard board.changeCount == copiedVersion else { return nil }
          PasteLease.restore(saved, to: board)
          return text
        }
        try? await Task.sleep(for: .milliseconds(15))
      } while ContinuousClock.now < deadline
      return nil
    }.value
    try Task.checkCancellation()
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
      let text, !text.isEmpty
    else { return nil }
    return RewriteSelection(text: text, target: editable && rangeText == text ? target : nil)
  }

  @MainActor static func captureForDelivery() async throws -> Self? {
    guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
      app.processIdentifier != ProcessInfo.processInfo.processIdentifier
    else { return nil }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 0.15)
    if let focus = elementAttr(root, kAXFocusedUIElementAttribute) {
      return capture(focus, in: app, root: root)
    }
    // Chromium can expose web focus on demand after an app-role request.
    guard attr(root, kAXRoleAttribute) != nil else { return nil }
    let deadline = ContinuousClock.now + .milliseconds(350)
    repeat {
      try await Task.sleep(for: .milliseconds(20))
      guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
      else { return nil }
      if let focus = elementAttr(root, kAXFocusedUIElementAttribute) {
        return capture(focus, in: app, root: root)
      }
    } while ContinuousClock.now < deadline
    return nil
  }

  static func capture(
    in application: NSRunningApplication? = NSWorkspace.shared.frontmostApplication
  ) -> EditTarget? {
    guard let app = application, app.processIdentifier != ProcessInfo.processInfo.processIdentifier
    else { return nil }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 0.15)
    guard let focus = elementAttr(root, kAXFocusedUIElementAttribute) else { return nil }
    return capture(focus, in: app, root: root)
  }

  private static func capture(
    _ focus: AXUIElement, in app: NSRunningApplication, root: AXUIElement
  ) -> Self? {
    let appID = app.bundleIdentifier ?? ""
    var e = focus
    if appID == "com.openai.codex", let editor = elementAttr(focus, "AXEditableAncestor"),
      (attr(editor, "AXDOMClassList") as? [String])?.contains("ProseMirror") == true
    {
      e = editor
    }
    let composer =
      appID == "com.openai.codex"
      && (attr(e, "AXDOMClassList") as? [String])?.contains("ProseMirror") == true
    guard attr(e, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole else { return nil }
    let chromiumNode = attr(e, "ChromeAXNodeId")
    if chromiumNode != nil, !composer {
      // Chromium exposes selection ranges on buttons and read-only fields too.
      var writable: DarwinBoolean = false
      if AXUIElementIsAttributeSettable(e, kAXValueAttribute as CFString, &writable) == .success,
        !writable.boolValue
      {
        return nil
      }
    }
    let caret = selection(e)
    var value = attr(e, kAXValueAttribute) as? String
    // Codex exposes the editor's CSS placeholder as 13 characters of AXValue
    // on this machine. Detect the placeholder element, independent of locale.
    if composer, caret == NSRange(location: 0, length: 0),
      let children = attr(e, kAXChildrenAttribute) as? [AXUIElement], children.count == 1,
      (attr(children[0], "AXDOMClassList") as? [String])?.contains("placeholder") == true
    {
      value = ""
    }
    return EditTarget(
      pid: app.processIdentifier, appID: appID, element: e, range: caret, initial: value,
      window: elementAttr(e, kAXWindowAttribute) ?? elementAttr(root, kAXFocusedWindowAttribute),
      frame: rect(e),
      chromiumNode: chromiumNode as? NSNumber, usesPaste: webEditor(e, appID),
      isCodexComposer: composer)
  }
  var precedingText: String {
    guard let initial, let pos = range?.location, pos <= (initial as NSString).length else {
      return ""
    }
    let start = max(0, pos - 160)
    return (initial as NSString).substring(with: NSRange(location: start, length: pos - start))
  }
  private var isEditable: Bool {
    guard let element else { return false }
    return isCodexComposer || isSettable(element, kAXSelectedTextAttribute)
      || isSettable(element, kAXValueAttribute)
  }
  private var textInRange: String? {
    guard let initial, let range, range.length > 0,
      NSMaxRange(range) <= (initial as NSString).length
    else { return nil }
    return (initial as NSString).substring(with: range)
  }
  private func sameWindow(_ live: Self) -> Bool {
    guard pid == live.pid, let window, let other = live.window else { return false }
    return CFEqual(window, other)
  }
  private func sameEditor(_ live: Self) -> Bool {
    guard pid == live.pid, let element, let other = live.element else { return false }
    if CFEqual(element, other) { return true }
    guard isCodexComposer, live.isCodexComposer, sameWindow(live) else { return false }
    if let chromiumNode, chromiumNode == live.chromiumNode { return true }
    return frame != nil && frame == live.frame && range != nil && live.range != nil
  }
  func sameFocus() -> Bool { Self.capture().map(sameEditor) ?? false }
  fileprivate func selectionIsCurrent() -> Bool {
    guard let live = Self.capture() else { return false }
    return sameEditor(live) && live.range == range && live.initial == initial
  }

  private func menuPaste() -> Bool {
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 0.15)
    guard let bar = elementAttr(root, kAXMenuBarAttribute) else { return false }
    func children(_ e: AXUIElement) -> [AXUIElement] {
      attr(e, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }
    for top in children(bar) {
      for menu in children(top) {
        for action in children(menu)
        where (attr(action, kAXMenuItemCmdCharAttribute) as? String)?.uppercased() == "V" {
          guard let mods = attr(action, kAXMenuItemCmdModifiersAttribute) as? NSNumber,
            mods.intValue == 0,
            attr(action, kAXEnabledAttribute) as? Bool == true
          else { continue }
          return AXUIElementPerformAction(action, kAXPressAction as CFString) == .success
        }
      }
    }
    return false
  }
  @MainActor func insert(_ text: String, replacing selectedText: String? = nil) async -> Bool {
    guard AXIsProcessTrusted(), let range,
      let live = Self.capture(), sameEditor(live), live.range == range, live.initial == initial,
      let field = live.element
    else { return false }
    if let selectedText {
      guard live.isEditable, live.textInRange == selectedText else { return false }
      // Codex can turn a large paste into an attachment. Keep replacement to one edit.
      if live.isCodexComposer && text.utf16.count > 2000 { return false }
    }
    if live.isCodexComposer, text.utf16.count > 2000 {
      return await live.insertCodexParagraphs(text)
    }
    return await live.insertOnce(text, in: field) != nil
  }

  @MainActor private func insertCodexParagraphs(_ text: String) async -> Bool {
    // Codex converts a large individual paste into an attachment. Smaller
    // pastes insert inline. Confirm each paste and its caret before continuing.
    var target = self
    var start = text.startIndex
    while start < text.endIndex {
      var end = start
      var length = 0
      while end < text.endIndex {
        let nextLength = text[end].utf16.count
        if end > start, length + nextLength > 2000 { break }
        length += nextLength
        text.formIndex(after: &end)
      }
      if end < text.endIndex {
        // Codex can add a paragraph break when a paste ends with a newline.
        // Carry boundary line breaks into the next paste with its text.
        while text.index(before: end) > start, text[text.index(before: end)].isNewline {
          text.formIndex(before: &end)
          length -= text[end].utf16.count
        }
      }
      let part = String(text[start..<end])
      guard !Task.isCancelled, let range = target.range,
        let focused = Self.capture(), target.sameEditor(focused),
        focused.initial == target.initial, focused.range == range, let field = focused.element
      else { return false }
      let nextCaret =
        end < text.endIndex
        ? NSRange(location: range.location + length, length: 0) : nil
      guard let written = await focused.insertOnce(part, in: field, nextCaret: nextCaret)
      else { return false }
      target = written
      start = end
    }
    return true
  }

  @MainActor private func insertOnce(
    _ text: String, in field: AXUIElement, nextCaret: NSRange? = nil
  ) async -> Self? {
    guard let range else { return nil }
    var expected: String?
    if let original = initial {
      guard NSMaxRange(range) <= (original as NSString).length else { return nil }
      expected = (original as NSString).replacingCharacters(in: range, with: text)
      if original == expected, nextCaret == nil { return self }
    }
    var wrote = false
    if !usesPaste, isSettable(field, kAXSelectedTextAttribute) {
      wrote =
        AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString)
        == .success
    }
    var lease: PasteLease?
    if !wrote {
      lease = PasteLease(text)
      if !menuPaste() { sendEditorShortcut(9, to: pid) }
    }
    defer { lease?.restore() }
    // Codex can replace its empty AXGroup with an AXTextArea on first input.
    // Read the live editor instead of verifying through the old proxy.
    let until = ProcessInfo.processInfo.systemUptime + 1.0
    repeat {
      if let current = Self.capture(), nextCaret == nil || current.range == nextCaret,
        sameEditor(current) || (isCodexComposer && current.isCodexComposer && sameWindow(current))
      {
        if let expected, current.initial == expected { return current }
        if expected == nil, let currentField = current.element {
          var inserted = CFRange(location: range.location, length: text.utf16.count)
          var value: CFTypeRef?
          if let parameter = AXValueCreate(.cfRange, &inserted),
            AXUIElementCopyParameterizedAttributeValue(
              currentField, kAXStringForRangeParameterizedAttribute as CFString,
              parameter, &value) == .success, value as? String == text
          {
            return current
          }
        }
      }
      if Task.isCancelled { return nil }
      try? await Task.sleep(for: .milliseconds(16))
    } while ProcessInfo.processInfo.systemUptime < until
    return nil
  }
  func editedFragment(original: String) -> String? {
    guard let live = Self.capture(), sameEditor(live), let initial, let range,
      NSMaxRange(range) <= (initial as NSString).length, let value = live.initial
    else { return nil }
    let before = (initial as NSString).substring(to: range.location)
    let after = (initial as NSString).substring(from: NSMaxRange(range))
    guard value.hasPrefix(before), value.hasSuffix(after) else { return nil }
    let length =
      (value as NSString).length - (before as NSString).length - (after as NSString).length
    guard length >= 0, length <= max(256, (original as NSString).length * 3) else { return nil }
    return (value as NSString).substring(
      with: NSRange(location: (before as NSString).length, length: length))
  }
}

@MainActor final class CorrectionTracker {
  private var editTimer: Timer?
  private var finishEdit: (() -> Void)?
  func finish() { finishEdit?() }
  func track(_ target: EditTarget, _ text: String, id: Int64, mode: VoiceMode, lexicon: Lexicon) {
    self.finish()
    let end = now() + 35
    var stable = text
    var pending = text
    var changed = now()
    func sample() -> Bool {
      guard let fragment = target.editedFragment(original: text), !fragment.isEmpty else {
        return false
      }
      if fragment != stable, fragment.hasSuffix(stable) && !fragment.hasPrefix(stable) {
        return false
      }
      if fragment != stable, fragment.hasPrefix(stable) {
        // Allow finishing a spelling at the end of a word, but not a new sentence.
        let suffix = fragment.dropFirst(stable.count)
        guard suffix.count <= 2, stable.last?.isLetter == true,
          suffix.allSatisfy({ $0.isASCII && $0.isLetter })
        else { return false }
      }
      if fragment != pending {
        pending = fragment
        changed = now()
      }
      if now() - changed >= 1.3 { stable = pending }
      return true
    }
    func finish(_ final: String) {
      if final != text {
        lexicon.correct(
          id: id, original: text, corrected: final, app: target.appID,
          learn: mode == .dictate)
      }
      editTimer?.invalidate()
      editTimer = nil
      finishEdit = nil
    }
    finishEdit = { finish(sample() ? pending : stable) }
    editTimer = Timer.scheduledTimer(withTimeInterval: 0.32, repeats: true) { _ in
      MainActor.assumeIsolated {
        if !sample() { finish(stable) } else if now() >= end { finish(pending) }
      }
    }
  }
}
