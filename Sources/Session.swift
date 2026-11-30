import AVFoundation
import AppKit
import SwiftUI

private let traceControls = ProcessInfo.processInfo.environment["YUJI_TEST_CONTROLS"] == "1"
private func traceControl(_ text: String) { if traceControls { fputs(text + "\n", stderr) } }
@MainActor private final class Capture {
  let id = UUID(), stream = AudioStream(), vocab: Vocabulary, app: String
  var recognitionContext = ""
  let mode: VoiceMode
  let selection: RewriteSelection?
  var pipeline: Task<[Transcript], Error>?
  init(_ mode: VoiceMode, _ app: String, _ vocab: Vocabulary, selection: RewriteSelection?) {
    self.mode = mode
    self.vocab = vocab
    self.app = app
    self.selection = selection
  }
}
@MainActor final class VoiceApp: NSObject, NSApplicationDelegate, ObservableObject {
  let speech = SpeechEngine(), writer = Writer(), lexicon = Lexicon(), keys = Hotkeys(),
    mic = Microphone()
  lazy var overlay = VoiceOverlay()
  lazy var ui = Windows(owner: self)
  let modelSettings = ModelSettings()
  lazy var updates = AppUpdates(owner: self)
  private var status: NSStatusItem!, meter: Timer?, sleepJob: Timer?, permissionTimer: Timer?
  private var active: Capture?, working: UUID?
  private var selectionTask: Task<Void, Never>?
  private var renderTask: Task<Void, Never>?
  private let edits = CorrectionTracker()
  private var keysInstalled = false
  @Published var permissionsReady = false
  @Published var lastResult = ""
  @Published var notice = ""
  var busy: Bool { modelSettings.running || selectionTask != nil || active != nil || working != nil }
  func applicationDidFinishLaunching(_ notification: Notification) {
    let handoff =
      ProcessInfo.processInfo.environment["YUJI_UPGRADE_DRAFT_BOARD"]
      ?? UserDefaults.standard.string(forKey: "updateDraftHandoff")
    UserDefaults.standard.removeObject(forKey: "updateDraftHandoff")
    if let name = handoff,
      name.hasPrefix("local.yuji.upgrade.")
    {
      let transfer = NSPasteboard(name: .init(name))
      lastResult = transfer.string(forType: .string) ?? ""
      transfer.releaseGlobally()
    }
    status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let menuIcon = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "svg")
      .flatMap { NSImage(contentsOf: $0) }
    menuIcon?.size = NSSize(width: 18, height: 18)
    menuIcon?.isTemplate = true
    menuIcon?.accessibilityDescription = "语记"
    status.button?.image =
      menuIcon ?? NSImage(systemSymbolName: "waveform", accessibilityDescription: "语记")
    status.button?.toolTip = "语记 · 本地语音输入"
    let menu = NSMenu()
    @discardableResult func item(_ title: String, _ action: Selector) -> NSMenuItem {
      let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
      i.target = self
      menu.addItem(i)
      return i
    }
    let dictate = item("", #selector(menuDictate))
    let translate = item("", #selector(menuTranslate))
    let rewrite = item("", #selector(menuRewrite))
    keys.bindingsChanged = { [weak keys] in
      guard let keys else { return }
      dictate.title = "开始听写　" + keys.bindings.dictate.title
      translate.title = "自动翻译　" + keys.bindings.translate.title
      rewrite.title = "语音改写" + (keys.bindings.rewrite.map { "　" + $0.title } ?? "")
    }
    keys.bindingsChanged()
    menu.addItem(.separator())
    item("模型管理…", #selector(models))
    item("快捷键…", #selector(shortcuts))
    item("个人词典…", #selector(dictionary))
    item("使用与权限…", #selector(help))
    item("识别历史…", #selector(history))
    item("上次成稿…", #selector(result))
    menu.addItem(.separator())
    item("检查更新…", #selector(checkForUpdates))
    item("退出语记", #selector(quit))
    status.menu = menu
    keys.toggle = { [weak self] m in self?.toggle(m) }
    keys.cancel = { [weak self] in
      guard let self, self.busy, !self.modelSettings.running else { return false }
      self.cancel()
      return true
    }
    overlay.bar.cancel = { [weak self] in self?.cancel() }
    overlay.bar.finish = { [weak self] in self?.finish() }
    checkPermissions()
    if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--launch-check" {
      let data = try? JSONSerialization.data(withJSONObject: [
        "keys": keysInstalled, "mic": AVCaptureDevice.authorizationStatus(for: .audio).rawValue,
        "pid": ProcessInfo.processInfo.processIdentifier,
        "customMenuIcon": menuIcon != nil && status.button?.image?.isTemplate == true,
      ])
      try? data?.write(to: URL(fileURLWithPath: CommandLine.arguments[2]), options: .atomic)
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { NSApp.terminate(nil) }
      return
    }
    if CommandLine.arguments.contains("--check-for-updates") {
      DispatchQueue.main.async { self.checkForUpdates() }
    } else if !ModelLibrary.ready {
      models()
    } else if !permissionsReady {
      ui.help()
    }
    if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized { mic.prepare() }
    permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.checkPermissions() }
    }
    Task {
      await Task.yield()
      warm()
    }
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    edits.finish()
    selectionTask?.cancel()
    renderTask?.cancel()
    active?.pipeline?.cancel()
    if active != nil { mic.end() }
    return .terminateNow
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    if !flag { if ModelLibrary.ready { ui.help() } else { models() } }
    return true
  }
  func checkPermissions() {
    let trusted = AXIsProcessTrusted()
    let keyStatus = trusted && keys.install()
    keysInstalled = keyStatus
    if traceControls && keyStatus != permissionsReady {
      traceControl(
        "shortcut ready: \(keyStatus) mic: \(AVCaptureDevice.authorizationStatus(for:.audio).rawValue)"
      )
    }
    let ready = keyStatus && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    if ready != permissionsReady { permissionsReady = ready }
  }
  func allowMic() {
    let state = AVCaptureDevice.authorizationStatus(for: .audio)
    if state == .notDetermined {
      AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
        DispatchQueue.main.async { self?.checkPermissions() }
      }
    } else if state != .authorized {
      NSWorkspace.shared.open(
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
    }
  }
  func allowAX() {
    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    NSWorkspace.shared.open(
      URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
  }
  func modelsDidChange() {
    warm()
    if !permissionsReady { ui.help() }
  }
  private func warm() {
    guard ModelLibrary.ready else { return }
    Task { try? await speech.warm() }
    Task { _ = try? await writer.container() }
    scheduleIdle()
  }
  private func scheduleIdle() {
    updates.resumeIfIdle()
    sleepJob?.invalidate()
    sleepJob = Timer.scheduledTimer(withTimeInterval: 600, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, !self.busy else { return }
        Task {
          await self.speech.releaseModels()
          await self.writer.releaseModels()
        }
      }
    }
  }
  @objc func models() { modelSettings.reload(); ui.models() }
  @objc func menuDictate() { toggle(.dictate) }
  @objc func menuTranslate() { toggle(.translate) }
  @objc func menuRewrite() { toggle(.rewrite) }
  @objc func dictionary() {
    edits.finish()
    ui.dictionary()
  }
  @objc func shortcuts() { ui.shortcuts() }
  @objc func help() { ui.help() }
  @objc func history() {
    edits.finish()
    ui.history()
  }
  @objc func result() { ui.result() }
  @objc func checkForUpdates() { updates.check() }
  @objc func quit() { NSApp.terminate(nil) }
  func toggle(_ mode: VoiceMode) {
    guard !updates.relaunching else { return }
    traceControl("toggle " + mode.rawValue)
    if active != nil {
      finish()
      return
    }
    guard !busy else { return }
    guard ModelLibrary.ready else { models(); return }
    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
      ui.help()
      allowMic()
      return
    }
    let origin = NSWorkspace.shared.frontmostApplication
    if mode == .rewrite {
      guard AXIsProcessTrusted() else {
        ui.help()
        allowAX()
        return
      }
      guard let origin else {
        show(message: "请先选中可读取的文字")
        return
      }
      selectionTask = Task {
        let selection = try? await EditTarget.captureSelection(in: origin)
        selectionTask = nil
        guard !Task.isCancelled else {
          scheduleIdle()
          return
        }
        guard let selection else {
          show(message: "请先选中可读取的文字")
          scheduleIdle()
          return
        }
        startCapture(mode, in: origin, selection: selection)
      }
    } else {
      startCapture(mode, in: origin, selection: nil)
    }
  }

  private func startCapture(
    _ mode: VoiceMode, in origin: NSRunningApplication?, selection: RewriteSelection?
  ) {
    edits.finish()
    sleepJob?.invalidate()
    overlay.show(.listening(mode))
    traceControl("panel visible \(overlay.panel.isVisible) window \(overlay.panel.windowNumber)")
    CATransaction.flush()
    let app = origin?.bundleIdentifier ?? ""
    let s = Capture(mode, app, lexicon.snapshot(app: app), selection: selection)
    active = s
    mic.begin(s.stream) { [weak self, weak s] error in
      guard let error else { return }
      DispatchQueue.main.async {
        guard let self, let s, self.active === s else { return }
        self.cancel()
        self.show(message: error.localizedDescription)
      }
    }
    s.recognitionContext = selection?.text ?? EditTarget.capture(in: origin)?.precedingText ?? ""
    Task { try? await speech.warm() }
    Task { _ = try? await writer.container() }
    var ticks = 0
    meter = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self, weak s] _ in
      MainActor.assumeIsolated {
        guard let self, let s else { return }
        self.overlay.bar.meter(s.stream.level())
        ticks += 1
        if ticks % 24 == 0, let audio = s.stream.chunk(final: false) { self.enqueue(audio, s) }
      }
    }
    RunLoop.main.add(meter!, forMode: .common)
  }
  private func enqueue(_ audio: [Float], _ s: Capture) {
    guard audio.count >= 1600 else { return }
    let previous = s.pipeline
    let engine = speech
    let words = s.vocab.recognitionTerms(app: s.app, context: s.recognitionContext)
    s.pipeline = Task {
      var all = try await previous?.value ?? []
      try Task.checkCancellation()
      if audio.contains(where: { abs($0) > 0.003 }) {
        let t = try await engine.read(audio, terms: words)
        if !t.text.isEmpty { all.append(t) }
      }
      return all
    }
  }
  func finish() {
    guard let s = active else { return }
    active = nil
    working = s.id
    meter?.invalidate()
    overlay.show(s.mode == .rewrite ? .rewriting : .thinking)
    renderTask = Task {
      await withCheckedContinuation { continuation in mic.end { continuation.resume() } }
      guard working == s.id else { return }
      if let tail = s.stream.chunk(final: true) { enqueue(tail, s) }
      do {
        let parts = try await s.pipeline?.value ?? []
        guard working == s.id else { return }
        guard !parts.isEmpty else { throw VoiceError("没有听到清晰的人声。") }
        let sourceText = parts.map(\.text).joined(separator: " ")
        let recordID = lexicon.record(raw: sourceText, mode: s.mode, app: s.app)
        let names = Array(s.vocab.ranked(for: s.app, text: sourceText).prefix(64).map(\.word))
        let raw = Transcript(
          text: BilingualText.canonicalTerms(sourceText, terms: names),
          language: parts.max(by: { $0.text.count < $1.text.count })!.language)
        let text: String
        if let selection = s.selection {
          text = try await writer.rewrite(selection.text, instruction: raw.text)
        } else {
          text = try await writer.write(
            raw, mode: s.mode, hints: s.vocab.hints(app: s.app, text: raw.text))
        }
        guard working == s.id else { return }
        if let recordID { lexicon.saveDraft(text, id: recordID) }
        lastResult = text
        notice = ""
        let delivery: DraftDelivery
        if let selection = s.selection {
          delivery = try await DraftDelivery.deliver(
            text, to: selection.target, replacing: selection.text)
        } else {
          delivery = try await DraftDelivery.deliver(text)
        }
        guard working == s.id else { return }
        working = nil
        overlay.finish(delivery)
        if s.mode != .rewrite, case .inserted(let target) = delivery, let recordID {
          edits.track(target, text, id: recordID, mode: s.mode, lexicon: lexicon)
        }
      } catch {
        guard working == s.id else { return }
        working = nil
        show(message: error.localizedDescription)
      }
      scheduleIdle()
    }
  }
  func cancel() {
    selectionTask?.cancel()
    renderTask?.cancel()
    active?.pipeline?.cancel()
    if active != nil { mic.end() }
    active = nil
    working = nil
    meter?.invalidate()
    overlay.hide()
    scheduleIdle()
  }
  private func show(message: String) {
    notice = message
    overlay.showNotice(message.count <= 16 ? message : "本次输入未完成，详情见菜单栏")
  }
}
