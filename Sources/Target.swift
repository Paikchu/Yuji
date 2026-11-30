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
  private typealias Backup = [[(NSPasteboard.PasteboardType, Data)]]
  private static var active: PasteLease?
  private let saved: Backup
  private let version: Int
  init(_ text: String) {
    let board = NSPasteboard.general
    if let previous = Self.active, board.changeCount == previous.version {
      saved = previous.saved
    } else {
      saved = (board.pasteboardItems ?? []).map { item in
        item.types.compactMap { t in item.data(forType: t).map { (t, $0) } }
      }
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
    board.clearContents()
    let items = saved.map { entries in
      let item = NSPasteboardItem()
      for (t, d) in entries { item.setData(d, forType: t) }
      return item
    }
    if !items.isEmpty { board.writeObjects(items) }
  }
}
enum DraftDelivery {
  case inserted(EditTarget)
  case copied
  case copyFailed

  @MainActor static func deliver(
    _ text: String, to target: EditTarget?, clipboard: NSPasteboard = .general
  ) async throws -> Self {
    try Task.checkCancellation()
    if let target, await target.insert(text) { return .inserted(target) }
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

  static func capture(
    in application: NSRunningApplication? = NSWorkspace.shared.frontmostApplication
  ) -> EditTarget? {
    guard let app = application, app.processIdentifier != ProcessInfo.processInfo.processIdentifier
    else { return nil }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 0.15)
    guard let focus = elementAttr(root, kAXFocusedUIElementAttribute) else { return nil }
    let appID = app.bundleIdentifier ?? ""
    var e = focus
    if appID == "com.openai.codex", let editor = elementAttr(focus, "AXEditableAncestor"),
      (attr(editor, "AXDOMClassList") as? [String])?.contains("ProseMirror") == true
    {
      e = editor
    }
    guard attr(e, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole else { return nil }
    let caret = selection(e)
    var value = attr(e, kAXValueAttribute) as? String
    // Codex exposes the editor's CSS placeholder as 13 characters of AXValue
    // on this machine. Detect the placeholder element, independent of locale.
    if appID == "com.openai.codex", caret == NSRange(location: 0, length: 0),
      let children = attr(e, kAXChildrenAttribute) as? [AXUIElement], children.count == 1,
      (attr(children[0], "AXDOMClassList") as? [String])?.contains("placeholder") == true
    {
      value = ""
    }
    return EditTarget(
      pid: app.processIdentifier, appID: appID, element: e, range: caret, initial: value,
      window: elementAttr(e, kAXWindowAttribute) ?? elementAttr(root, kAXFocusedWindowAttribute),
      frame: rect(e),
      chromiumNode: attr(e, "ChromeAXNodeId") as? NSNumber, usesPaste: webEditor(e, appID))
  }
  var precedingText: String {
    guard let initial, let pos = range?.location, pos <= (initial as NSString).length else {
      return ""
    }
    let start = max(0, pos - 160)
    return (initial as NSString).substring(with: NSRange(location: start, length: pos - start))
  }
  private func sameWindow(_ live: Self) -> Bool {
    guard pid == live.pid, let window, let other = live.window else { return false }
    return CFEqual(window, other)
  }
  private func sameEditor(_ live: Self) -> Bool {
    guard pid == live.pid, let element, let other = live.element else { return false }
    if CFEqual(element, other) { return true }
    guard appID == "com.openai.codex", sameWindow(live) else { return false }
    if let chromiumNode, chromiumNode == live.chromiumNode { return true }
    return frame != nil && frame == live.frame && range != nil && live.range != nil
  }
  func sameFocus() -> Bool { Self.capture().map(sameEditor) ?? false }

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
  private func pasteShortcut() {
    let source = CGEventSource(stateID: .combinedSessionState)
    for down in [true, false] {
      let event = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: down)
      event?.setIntegerValueField(.eventSourceUserData, value: 90731)
      event?.flags = .maskCommand
      event?.postToPid(pid)
    }
  }
  @MainActor func insert(_ text: String) async -> Bool {
    guard AXIsProcessTrusted(), let range,
      let live = Self.capture(), sameEditor(live), live.range == range, live.initial == initial,
      let field = live.element
    else { return false }
    var expected: String?
    if let original = initial {
      guard NSMaxRange(range) <= (original as NSString).length else { return false }
      expected = (original as NSString).replacingCharacters(in: range, with: text)
      if original == expected { return true }
    }
    var wrote = false
    var settable: DarwinBoolean = false
    if !live.usesPaste,
      AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &settable)
        == .success, settable.boolValue
    {
      wrote =
        AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString)
        == .success
    }
    var lease: PasteLease?
    if !wrote {
      lease = PasteLease(text)
      if !live.menuPaste() { live.pasteShortcut() }
    }
    defer { lease?.restore() }
    // Codex can replace its empty AXGroup with an AXTextArea on first input.
    // Read the live editor instead of verifying through the old proxy.
    let until = ProcessInfo.processInfo.systemUptime + 1.0
    repeat {
      if let current = Self.capture(),
        live.sameEditor(current) || (appID == "com.openai.codex" && live.sameWindow(current))
      {
        if let expected, current.initial == expected { return true }
        if expected == nil, let currentField = current.element {
          var inserted = CFRange(location: range.location, length: text.utf16.count)
          var value: CFTypeRef?
          if let parameter = AXValueCreate(.cfRange, &inserted),
            AXUIElementCopyParameterizedAttributeValue(
              currentField, kAXStringForRangeParameterizedAttribute as CFString,
              parameter, &value) == .success, value as? String == text
          {
            return true
          }
        }
      }
      if Task.isCancelled { return false }
      try? await Task.sleep(for: .milliseconds(16))
    } while ProcessInfo.processInfo.systemUptime < until
    return false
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
