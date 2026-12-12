// swiftc Sources/{BottomPanel,Shortcut,ImageSkill,Overlay,FileTaskPanel}.swift Verification/VoiceFileHandoffChecks.swift -o /tmp/yuji-transfer && /tmp/yuji-transfer
import AppKit

struct VoiceError: Error {
  let message: String
  init(_ message: String) { self.message = message }
}

enum DraftDelivery {
  case inserted, pasteRequested, unverifiedRewriteCopied, unverifiedSkillPaste, unchanged
  case partiallyPasted, copied, copyFailed, clipboardChanged
}

@main @MainActor struct VoiceFileHandoffChecks {
  static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
      try! await Task.sleep(for: .milliseconds(300))
      let front = NSWorkspace.shared.frontmostApplication
      let voice = VoiceOverlay()
      let file = FileTaskPanel()
      let id = UUID()
      var cancellations = 0
      voice.show(.listening(.dictate))
      try! await Task.sleep(for: .milliseconds(280))
      if let source = voice.fileHandoff {
        precondition(source.size == NSSize(width: 134, height: 28))
      }
      let label = "3 个文件"
      let screen = voice.panel.screen
      voice.show(.listening(.rewrite, hint: "说出改写要求"))
      voice.show(.rewriting)
      voice.bar.reach(.composing)
      precondition(voice.bar.accessibilityLabel() == "改写中" && file.running == nil)
      voice.hide()
      try! await Task.sleep(for: .milliseconds(150))
      voice.show(.listening(.rewrite, prompt: label), on: screen)
      try! await Task.sleep(for: .milliseconds(290))
      voice.show(.fileCommand(label))
      voice.choose([("压缩图片", {})])
      precondition(voice.panel.isVisible && !voice.panel.ignoresMouseEvents && file.running == nil)
      precondition(voice.panel.screen == screen && !voice.panel.isKeyWindow)
      voice.hide()
      try! await Task.sleep(for: .milliseconds(150))
      voice.show(.listening(.rewrite, prompt: label))
      try! await Task.sleep(for: .milliseconds(300))
      let frame = voice.panel.frame
      let size = voice.fileHandoff?.size
      voice.show(.fileCommand(label))
      voice.bar.reach(.recognizing(completed: 1, total: 2))
      voice.bar.reach(.composing)
      try! await Task.sleep(for: .milliseconds(360))
      precondition(voice.panel.isVisible && !voice.panel.ignoresMouseEvents && file.running == nil)
      precondition(voice.fileHandoff?.size == size && voice.panel.frame == frame)
      precondition(voice.bar.accessibilityLabel()?.contains(label) == true)
      if let size {
        var pendingCancelled = false
        voice.bar.cancel = { pendingCancelled = true }
        voice.bar.finish = { fatalError("Finished the same recording twice") }
        for x in [frame.width / 2 + size.width / 2 - 14, frame.width / 2 - size.width / 2 + 14] {
          for event in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let click = NSEvent.mouseEvent(with: event, location: NSPoint(x: x, y: frame.height / 2),
              modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
              windowNumber: voice.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            voice.panel.sendEvent(click)
          }
        }
        precondition(pendingCancelled)
      }
      file.start(id, name: "文件处理", input: label, screen: voice.panel.screen,
                 from: voice.fileHandoff) { cancellations += 1 }
      voice.hide()
      let hud = app.windows.compactMap { $0 as? NSPanel }.first { $0.isVisible && $0 !== voice.panel }!
      precondition(!hud.ignoresMouseEvents && !hud.isKeyWindow)
      precondition(hud.frame.midX == frame.midX && hud.frame.minY == frame.minY)
      let initial = hud.frame
      file.preparing(id, attempt: 1, limit: 5, count: 3)
      try! await Task.sleep(for: .milliseconds(350))
      precondition(!voice.panel.isVisible && hud.isVisible && file.running == id && hud.frame == initial)
      file.beginFile(id, name: "压缩图片", input: "照片.png", index: 1, total: 3)
      file.update(id, stage: .reported(0.6))
      try! await Task.sleep(for: .milliseconds(200))
      let center = BottomPanelPlacement.gap + BottomPanelStyle.fileHeight / 2
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let click = NSEvent.mouseEvent(with: type, location: NSPoint(x: center, y: center),
          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: hud.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        app.postEvent(click, atStart: false)
      }
      try! await Task.sleep(for: .milliseconds(150))
      precondition(cancellations == 1)
      file.finish(id, .cancelled)
      precondition(NSWorkspace.shared.frontmostApplication == front)
      print("PASS text rewrite, stable file label through recognition, choice before handoff and cancellation at both stages")
      exit(0)
    }
    app.run()
  }
}
