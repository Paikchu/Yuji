// Build as a macOS app with bundle identifier local.yuji.paste-only.
// The test reads the draft via AXHelp. The app gets neither AXValue nor a caret.
import AppKit

final class PasteOnlyEditor: NSView {
  private var draft = ""

  override var acceptsFirstResponder: Bool { true }
  override func isAccessibilityElement() -> Bool { true }
  override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
  override func accessibilityHelp() -> String? { draft }
  override func isAccessibilityFocused() -> Bool { window?.firstResponder === self }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "v"
    else { return super.performKeyEquivalent(with: event) }
    if let text = NSPasteboard.general.string(forType: .string) { draft += text }
    return true
  }
}

@main struct PasteOnlyHost {
  @MainActor static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let editor = PasteOnlyEditor()
    let window = NSWindow(contentRect: NSRect(x: 100, y: 120, width: 420, height: 180),
      styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.title = "语记 · 无光标验收"
    window.contentView = editor
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(editor)
    app.activate(ignoringOtherApps: true)
    app.run()
  }
}
