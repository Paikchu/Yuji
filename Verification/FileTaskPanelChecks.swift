// Run in a macOS desktop session. No models, personal files or permissions are required.
// swiftc Sources/{ImageSkill,FileTaskPanel}.swift Verification/FileTaskPanelChecks.swift -o /tmp/yuji-panel && /tmp/yuji-panel
import AppKit

struct VoiceError: Error {
  let message: String
  init(_ message: String) { self.message = message }
}

@main struct FileTaskPanelChecks {
  @MainActor static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    status.button?.image = NSImage(systemSymbolName: "doc", accessibilityDescription: "文件测试")
    let panel = FileTaskPanel()
    let id = UUID()
    Task { @MainActor in
      try! await Task.sleep(for: .milliseconds(300))
      let button = status.button!
      let anchor = button.window!.convertToScreen(button.convert(button.bounds, to: nil))
      let visible = button.window!.screen!.visibleFrame
      let front = NSWorkspace.shared.frontmostApplication
      panel.start(id, name: "压缩图片", input: "会议资料附件 123.png", button: button, cancel: {})
      try! await Task.sleep(for: .milliseconds(180))
      let hud = app.windows.compactMap { $0 as? NSPanel }.first { $0.isVisible && $0.frame.width == 254 }!
      precondition(!hud.isKeyWindow && NSWorkspace.shared.frontmostApplication == front)
      precondition(hud.frame.maxY <= anchor.minY && anchor.minY - hud.frame.maxY <= 8)
      precondition(visible.contains(hud.frame) && hud.frame.minX <= anchor.midX && hud.frame.maxX >= anchor.midX)
      print("PASS status item", anchor, "file task", hud.frame, "without focus change")
      let secondary = NSRect(x: -1280, y: -620, width: 1280, height: 720)
      let edge = NSRect(x: -23, y: 100, width: 23, height: 23)
      precondition(secondary.contains(FileTaskPanel.frame(size: hud.frame.size, anchor: edge, visible: secondary)))
      panel.update(id, stage: .processing)
      try! await Task.sleep(for: .milliseconds(200))
      if CommandLine.arguments.count == 2, let view = hud.contentView,
         let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
      }
      panel.finish(id, .saved("已另存 141 KB · 示例 - 处理后.jpg"))
      let next = UUID()
      panel.start(next, name: "名单去重", button: button, cancel: {})
      panel.finish(id, .failed("旧任务"))
      try! await Task.sleep(for: .milliseconds(3200))
      precondition(panel.running == next && hud.isVisible)
      panel.finish(next, .cancelled)
      try! await Task.sleep(for: .milliseconds(3200))
      precondition(!hud.isVisible && panel.running == nil)
      print("PASS second screen bounds, stale completion ignored and automatic dismissal")
      NSStatusBar.system.removeStatusItem(status)
      exit(0)
    }
    app.run()
  }
}
