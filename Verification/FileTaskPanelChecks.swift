// Run in a macOS desktop session. No models, personal files or permissions are required.
// swiftc Sources/{ImageSkill,BottomPanel,FileTaskPanel}.swift Verification/FileTaskPanelChecks.swift -o /tmp/yuji-panel && /tmp/yuji-panel
import AppKit

struct VoiceError: Error {
  let message: String
  init(_ message: String) { self.message = message }
}

@main struct FileTaskPanelChecks {
  @MainActor static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let panel = FileTaskPanel()
    let id = UUID()
    Task { @MainActor in
      try! await Task.sleep(for: .milliseconds(300))
      let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
      let visible = screen.visibleFrame
      let front = NSWorkspace.shared.frontmostApplication
      panel.start(id, name: "压缩图片", input: "会议资料附件 123.png", screen: screen, cancel: {})
      try! await Task.sleep(for: .milliseconds(180))
      let hud = app.windows.compactMap { $0 as? NSPanel }.first { $0.isVisible }!
      precondition(!hud.isKeyWindow && !hud.ignoresMouseEvents && NSWorkspace.shared.frontmostApplication == front)
      precondition(visible.contains(hud.frame))
      precondition(abs(visible.midX - hud.frame.midX) <= 1 && abs(visible.minY - hud.frame.minY) <= 1)
      print("PASS visible screen", visible, "bottom-center file task", hud.frame, "without focus change")
      let secondary = NSRect(x: -1280, y: -620, width: 1280, height: 720)
      let placement = BottomPanelPlacement(visible: secondary)
      let voice = placement.frame(size: NSSize(width: 320, height: 70), bottomInset: 18)
      let file = placement.frame(size: hud.frame.size, bottomInset: BottomPanelPlacement.gap)
      precondition(secondary.contains(file) && file.midX == voice.midX && file.minY == voice.minY)
      panel.update(id, stage: .processing)
      panel.update(id, stage: .reported(0.62))
      panel.update(id, stage: .reported(0.3))
      panel.update(id, stage: .reported(.nan))
      panel.update(UUID(), stage: .reported(0.95))
      try! await Task.sleep(for: .milliseconds(200))
      if CommandLine.arguments.count == 2, let view = hud.contentView,
         let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
      }
      panel.update(id, stage: .saving)
      panel.finish(id, .saved(file: "示例 - 处理后.jpg", size: "141 KB"))
      precondition(hud.ignoresMouseEvents)
      let recording = BottomPanelPlacement(visible: visible)
        .frame(size: NSSize(width: 320, height: 70), bottomInset: 18)
      panel.avoidOverlap(with: recording)
      precondition(hud.isVisible && !recording.intersects(hud.frame))
      let next = UUID()
      var cancellations = 0
      panel.start(next, name: "名单去重", screen: screen) { cancellations += 1 }
      precondition(abs(visible.minY - hud.frame.minY) <= 1)
      panel.finish(id, .failed("旧任务"))
      try! await Task.sleep(for: .milliseconds(3200))
      precondition(panel.running == next && hud.isVisible)
      let center = BottomPanelPlacement.gap + 26
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let click = NSEvent.mouseEvent(with: type, location: NSPoint(x: center, y: center),
          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: hud.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        NSApp.postEvent(click, atStart: false)
      }
      try! await Task.sleep(for: .milliseconds(220))
      precondition(cancellations == 1 && !hud.isKeyWindow && NSWorkspace.shared.frontmostApplication == front)
      print("PASS cancel button delivered exactly once without taking focus")
      panel.finish(next, .cancelled)
      precondition(hud.ignoresMouseEvents)
      try! await Task.sleep(for: .milliseconds(3200))
      precondition(!hud.isVisible && panel.running == nil)
      print("PASS second screen bounds, stale completion ignored and automatic dismissal")
      exit(0)
    }
    app.run()
  }
}
