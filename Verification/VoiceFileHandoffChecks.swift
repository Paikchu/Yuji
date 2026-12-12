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
      voice.show(.listening(.rewrite, prompt: label))
      try! await Task.sleep(for: .milliseconds(300))
      let frame = voice.panel.frame
      file.start(id, name: "识别指令", input: label, screen: voice.panel.screen,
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
      let screen = file.screen
      file.dismissForChoice(id)
      voice.choose([("压缩图片", {})], on: screen)
      precondition(voice.panel.isVisible && !voice.panel.ignoresMouseEvents && !hud.isVisible)
      precondition(voice.panel.screen == screen && abs(voice.panel.frame.midX - frame.midX) <= 1)
      precondition(!voice.panel.isKeyWindow && NSWorkspace.shared.frontmostApplication == front)
      voice.hide()
      print("PASS compact width, anchored handoff, early generation, cancellation and skill choices without stealing focus")
      exit(0)
    }
    app.run()
  }
}
