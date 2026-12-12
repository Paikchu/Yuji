// Run in a macOS desktop session. No models, personal files or permissions are required.
// swiftc Sources/{TaskFile,BottomPanel,FileTaskPanel}.swift Verification/FileTaskPanelChecks.swift -o /tmp/yuji-panel && /tmp/yuji-panel
import AppKit

struct VoiceError: Error {
  let message: String
  init(_ message: String) { self.message = message }
}

@main struct FileTaskPanelChecks {
  static func checkFractions() {
    var first = FileProgress(index: 1, total: 10)
    precondition(first.fraction == nil && !first.advance(.saving))
    first.auditing = true
    precondition(first.advance(.saving) && !first.auditing && first.fraction == nil)
    var fourth = FileProgress(index: 4, total: 10)
    precondition(fourth.fraction == 0.3)
    precondition(fourth.advance(.reported(0.6)) && fourth.fraction == 0.36)
    for value in [0.6, 0.5, .nan, .infinity, 1.1] {
      precondition(!fourth.advance(.reported(value)) && fourth.fraction == 0.36)
    }
    precondition(fourth.advance(.saving) && fourth.fraction == 0.4)
    var last = FileProgress(index: 10000, total: 10000)
    precondition(last.advance(.reported(1)) && last.fraction == 0.99)
    precondition(last.advance(.saving) && last.fraction == 0.99)
    print("PASS batch fractions, unmeasurable scripts, and no 100% before successful save")
  }

  @MainActor static func main() {
    checkFractions()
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
      @MainActor func snapshot(_ suffix: String = "") {
        guard CommandLine.arguments.count == 2, let view = hud.contentView,
          let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        var destination = URL(fileURLWithPath: CommandLine.arguments[1])
        if !suffix.isEmpty {
          destination = destination.deletingPathExtension().appendingPathExtension(suffix + ".png")
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try! bitmap.representation(using: .png, properties: [:])!.write(to: destination)
      }
      snapshot()
      panel.update(id, stage: .auditing)
      try! await Task.sleep(for: .milliseconds(240))
      snapshot("audit")
      panel.update(id, stage: .saving)
      let workingFrame = hud.frame
      panel.finish(id, .saved(file: "示例 - 处理后.jpg", size: "141 KB"))
      try! await Task.sleep(for: .milliseconds(320))
      precondition(hud.ignoresMouseEvents && hud.frame == workingFrame)
      snapshot("saved")
      let recording = BottomPanelPlacement(visible: visible)
        .frame(size: NSSize(width: 320, height: 70), bottomInset: 18)
      panel.avoidOverlap(with: recording)
      precondition(hud.isVisible && !recording.intersects(hud.frame))
      let next = UUID()
      var cancellations = 0
      panel.start(next, name: "名单去重", screen: screen) { cancellations += 1 }
      precondition(abs(visible.minY - hud.frame.minY) <= 1)
      panel.finish(id, .failed("旧任务"))
      panel.preparing(next, attempt: 1, limit: 5, count: 10)
      try! await Task.sleep(for: .milliseconds(220))
      snapshot("prepare")
      let previousFrame = hud.frame
      panel.packageDownload(name: "pypdf", fraction: 0.64)
      try! await Task.sleep(for: .milliseconds(200))
      precondition(panel.running == next && !hud.ignoresMouseEvents && hud.frame == previousFrame)
      snapshot("download")
      panel.preparing(next, attempt: 5, limit: 5, count: 10)
      panel.packageDownload(name: "pypdf", fraction: 1)
      try! await Task.sleep(for: .milliseconds(200))
      snapshot("verify")
      panel.packageDownloadEnded()
      precondition(panel.running == next && hud.isVisible && !hud.ignoresMouseEvents)
      panel.update(next, stage: .reported(0.9))
      try! await Task.sleep(for: .milliseconds(220))
      snapshot("retry")
      panel.beginFile(next, name: "名单去重", input: "报名名单 04.txt", index: 4, total: 10)
      panel.update(next, stage: .reported(0.6))
      panel.preparing(id, attempt: 1, limit: 5, count: 10)
      panel.beginFile(id, name: "旧任务", input: "旧文件", index: 1, total: 2)
      try! await Task.sleep(for: .milliseconds(220))
      snapshot("batch")
      panel.beginFile(next, name: "名单去重", input: "报名名单 05.txt", index: 5, total: 10)
      try! await Task.sleep(for: .milliseconds(2600))
      precondition(panel.running == next && hud.isVisible)
      snapshot("legacy")
      panel.packageDownload(name: "charset-normalizer", fraction: nil)
      try! await Task.sleep(for: .milliseconds(200))
      snapshot("checking")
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
      panel.packageDownload(name: "pypdf", fraction: 0.8)
      panel.packageDownloadEnded()
      precondition(hud.isVisible && hud.ignoresMouseEvents)
      try! await Task.sleep(for: .milliseconds(3200))
      precondition(!hud.isVisible && panel.running == nil)
      print("PASS second screen bounds, stale completion ignored and automatic dismissal")
      for partial in [true, false] {
        let batch = UUID()
        panel.start(batch, name: "名单去重", screen: screen) {}
        panel.beginFile(batch, name: "名单去重", input: "报名名单 10.txt", index: 10, total: 10)
        panel.finish(batch, .batch(partial ? "成功 9 个，失败 1 个" : "已另存 10 个文件", hasFailures: partial))
        try! await Task.sleep(for: .milliseconds(220))
        precondition(hud.ignoresMouseEvents && panel.running == nil)
        snapshot(partial ? "partial" : "complete")
      }
      print("PASS preparation, retry, batch processing, partial and complete summaries")
      panel.packageDownload(name: "qrcode", fraction: 0.72)
      try! await Task.sleep(for: .milliseconds(3100))
      precondition(hud.isVisible && hud.ignoresMouseEvents && !hud.isKeyWindow && panel.running == nil)
      snapshot("standalone")
      panel.packageDownloadEnded()
      precondition(!hud.isVisible)
      panel.packageDownload(name: "pypdf", fraction: nil)
      let fresh = UUID()
      panel.start(fresh, name: "整理表格", screen: screen) {}
      panel.packageDownloadEnded()
      precondition(hud.isVisible && !hud.ignoresMouseEvents && panel.running == fresh)
      print("PASS package notice restores active state, retains cancel, ignores stale dismissals")
      exit(0)
    }
    app.run()
  }
}
