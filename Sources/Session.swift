import AVFoundation
import AppKit
import SwiftUI

private let traceControls = ProcessInfo.processInfo.environment["YUJI_TEST_CONTROLS"] == "1"
private func traceControl(_ text: String) { if traceControls { fputs(text + "\n", stderr) } }
final class Hotkeys {
  var toggle: (VoiceMode) -> Void = { _ in }
  var shift: () -> Void = {}
  var cancel: () -> Bool = { false }
  var onDiscardEdit: () -> Void = {}
  private var sessionTap: CFMachPort?
  private var modifierTap: CFMachPort?
  private var held = false
  private var leftShift = false
  private var lastDown: UInt64 = 0

  private func modifier(_ event: CGEvent) -> Bool {
    let key = event.getIntegerValueField(.keyboardEventKeycode)
    if key == 56 {
      let down = event.flags.contains(.maskShift)
      if down && !leftShift && held { DispatchQueue.main.async { self.shift() } }
      leftShift = down
      return false
    }
    guard key == 63 else { return false }
    let down = event.flags.contains(.maskSecondaryFn)
    if down && !held && event.timestamp != lastDown {
      lastDown = event.timestamp
      held = true
      let mode: VoiceMode =
        (leftShift || CGEventSource.keyState(.combinedSessionState, key: 56))
        ? .translate : .dictate
      traceControl("Fn " + mode.rawValue)
      DispatchQueue.main.async { self.toggle(mode) }
    } else if !down {
      held = false
    }
    return true
  }
  private func attach(_ tap: CFMachPort) {
    let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
  }
  func install() -> Bool {
    if sessionTap != nil { return true }
    let context = Unmanaged.passUnretained(self).toOpaque()
    // macOS can consume Globe/Fn before it reaches session-level event taps.
    modifierTap = CGEvent.tapCreate(
      tap: .cghidEventTap, place: .headInsertEventTap, options: .listenOnly,
      eventsOfInterest: 1 << CGEventType.flagsChanged.rawValue,
      callback: { _, type, event, ptr in
        let keys = Unmanaged<Hotkeys>.fromOpaque(ptr!).takeUnretainedValue()
        if type == .flagsChanged {
          _ = keys.modifier(event)
        } else if let tap = keys.modifierTap {
          CGEvent.tapEnable(tap: tap, enable: true)
          keys.held = false
        }
        return Unmanaged.passUnretained(event)
      }, userInfo: context)
    let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
    sessionTap = CGEvent.tapCreate(
      tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
      eventsOfInterest: CGEventMask(mask),
      callback: { _, type, event, ptr in
        let keys = Unmanaged<Hotkeys>.fromOpaque(ptr!).takeUnretainedValue()
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
          if let tap = keys.sessionTap { CGEvent.tapEnable(tap: tap, enable: true) }
          keys.held = false
          return Unmanaged.passUnretained(event)
        }
        if type == .flagsChanged && keys.modifier(event) { return nil }
        if type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
          let key = event.getIntegerValueField(.keyboardEventKeycode)
          let flags = event.flags
          if (key == 6 || key == 9) && flags.contains(.maskCommand)
            && event.getIntegerValueField(.eventSourceUserData) != 90731
          {
            keys.onDiscardEdit()
          }
          if key == 49 && flags.contains([.maskControl, .maskAlternate]) {
            let mode: VoiceMode = flags.contains(.maskShift) ? .translate : .dictate
            DispatchQueue.main.async { keys.toggle(mode) }
            return nil
          }
          if key == 53 && keys.cancel() { return nil }
        }
        return Unmanaged.passUnretained(event)
      }, userInfo: context)
    guard let sessionTap else {
      modifierTap = nil
      return false
    }
    if let modifierTap { attach(modifierTap) }
    attach(sessionTap)
    return true
  }

}
private final class Capture {
  let id = UUID(), stream = AudioStream(), vocab: Vocabulary, app: String
  var recognitionContext = ""
  var mode: VoiceMode
  var pipeline: Task<[Transcript], Error>?
  var recordingStarted = 0.0
  init(_ mode: VoiceMode, _ app: String, _ vocab: Vocabulary) {
    self.mode = mode
    self.vocab = vocab
    self.app = app
  }
}
@MainActor final class VoiceApp: NSObject, NSApplicationDelegate, ObservableObject {
  let speech = SpeechEngine(), writer = Writer(), lexicon = Lexicon(), keys = Hotkeys(),
    mic = Microphone()
  lazy var overlay = VoiceOverlay()
  lazy var ui = Windows(owner: self)
  lazy var updates = AppUpdates(owner: self)
  private var status: NSStatusItem!, meter: Timer?, sleepJob: Timer?, permissionTimer: Timer?,
    editTimer: Timer?
  private var active: Capture?, working: UUID?
  private var renderTask: Task<Void, Never>?
  private var keysInstalled = false
  @Published var permissionsReady = false
  @Published var lastResult = ""
  @Published var notice = ""
  var busy: Bool { active != nil || working != nil }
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
    status.button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "语记")
    status.button?.toolTip = "语记 · 本地语音输入"
    let menu = NSMenu()
    func item(_ title: String, _ action: Selector) {
      let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
      i.target = self
      menu.addItem(i)
    }
    item("开始听写　Fn", #selector(menuDictate))
    item("自动翻译　Fn ⇧", #selector(menuTranslate))
    menu.addItem(.separator())
    item("个人词典…", #selector(dictionary))
    item("使用与权限…", #selector(help))
    item("上次成稿…", #selector(result))
    menu.addItem(.separator())
    item("检查更新…", #selector(checkForUpdates))
    item("退出语记", #selector(quit))
    status.menu = menu
    keys.onDiscardEdit = { [weak self] in self?.editTimer?.invalidate() }
    keys.toggle = { [weak self] m in self?.toggle(m) }
    keys.shift = { [weak self] in self?.switchTranslation() }
    keys.cancel = { [weak self] in
      guard let self, self.busy else { return false }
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
      ])
      try? data?.write(to: URL(fileURLWithPath: CommandLine.arguments[2]), options: .atomic)
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { NSApp.terminate(nil) }
      return
    }
    if CommandLine.arguments.contains("--check-for-updates") {
      DispatchQueue.main.async { self.checkForUpdates() }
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
    renderTask?.cancel()
    active?.pipeline?.cancel()
    if active != nil { mic.end() }
    return .terminateNow
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    if !flag { ui.help() }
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
  private func warm() {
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
  @objc func menuDictate() { toggle(.dictate) }
  @objc func menuTranslate() { toggle(.translate) }
  @objc func dictionary() { ui.dictionary() }
  @objc func help() { ui.help() }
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
    guard working == nil else { return }
    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
      ui.help()
      allowMic()
      return
    }
    editTimer?.invalidate()
    sleepJob?.invalidate()
    let origin = NSWorkspace.shared.frontmostApplication
    overlay.show(.listening(mode))
    traceControl("panel visible \(overlay.panel.isVisible) window \(overlay.panel.windowNumber)")
    CATransaction.flush()
    let app = origin?.bundleIdentifier ?? ""
    let s = Capture(mode, app, lexicon.snapshot(app: app))
    active = s
    s.recordingStarted = now()
    mic.begin(s.stream) { [weak self, weak s] error in
      guard let error else { return }
      DispatchQueue.main.async {
        guard let self, let s, self.active === s else { return }
        self.cancel()
        self.show(message: error.localizedDescription)
      }
    }
    s.recognitionContext = EditTarget.capture(in: origin)?.precedingText ?? ""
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
  private func switchTranslation() {
    guard let s = active, now() - s.recordingStarted < 0.55 else { return }
    s.mode = .translate
    overlay.show(.listening(.translate))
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
    overlay.show(.thinking)
    renderTask = Task {
      await withCheckedContinuation { continuation in mic.end { continuation.resume() } }
      guard working == s.id else { return }
      if let tail = s.stream.chunk(final: true) { enqueue(tail, s) }
      do {
        let parts = try await s.pipeline?.value ?? []
        guard working == s.id else { return }
        guard !parts.isEmpty else { throw VoiceError("没有听到清晰的人声。") }
        let sourceText = parts.map(\.text).joined(separator: " ")
        let names = Array(s.vocab.ranked(for: s.app, text: sourceText).prefix(64).map(\.word))
        let raw = Transcript(
          text: BilingualText.canonicalTerms(sourceText, terms: names),
          language: parts.max(by: { $0.text.count < $1.text.count })!.language)
        let text = try await writer.write(
          raw, mode: s.mode, hints: s.vocab.hints(app: s.app, text: raw.text))
        guard working == s.id else { return }
        lastResult = text
        notice = ""
        let delivery = try await DraftDelivery.deliver(text)
        guard working == s.id else { return }
        working = nil
        overlay.finish(delivery)
        if case .inserted(let target) = delivery { track(target, text) }
      } catch {
        guard working == s.id else { return }
        working = nil
        show(message: error.localizedDescription)
      }
      scheduleIdle()
    }
  }
  func cancel() {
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
  private func track(_ t: EditTarget, _ text: String) {
    editTimer?.invalidate()
    let end = now() + 35
    var seenOriginal = false
    var last = text
    var changed = 0.0
    editTimer = Timer.scheduledTimer(withTimeInterval: 0.32, repeats: true) { [weak self] timer in
      MainActor.assumeIsolated {
        guard let self, now() < end, let fragment = t.editedFragment(original: text) else {
          timer.invalidate()
          return
        }
        if fragment == text {
          seenOriginal = true
          last = text
          return
        }
        guard seenOriginal else { return }
        if last != fragment {
          last = fragment
          changed = now()
          return
        }
        if now() - changed > 1.3 {
          self.lexicon.observe(original: text, corrected: last, app: t.appID)
          timer.invalidate()
        }
      }
    }
  }
}
