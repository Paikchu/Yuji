import AVFoundation
import AppKit
import SwiftUI

private let traceControls = ProcessInfo.processInfo.environment["YUJI_TEST_CONTROLS"] == "1"
private func traceControl(_ text: String) { if traceControls { fputs(text + "\n", stderr) } }
private enum CapturePurpose {
  case voice(VoiceMode)
  case command([VoiceSkill])
  case skill(VoiceSkill)
}

@MainActor private final class Capture {
  let id = UUID(), stream = AudioStream(), vocab: Vocabulary, app: String
  let purpose: CapturePurpose
  let origin: NSRunningApplication?
  let selection: RewriteSelection?
  let caret: EditTarget?
  var recognitionContext = ""
  var pipeline: Task<[Transcript], Error>?

  init(
    _ purpose: CapturePurpose, origin: NSRunningApplication?, vocab: Vocabulary,
    selection: RewriteSelection?, caret: EditTarget?
  ) {
    self.purpose = purpose
    self.origin = origin
    self.app = origin?.bundleIdentifier ?? ""
    self.vocab = vocab
    self.selection = selection
    self.caret = caret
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
    item("使用引导…", #selector(showOnboarding))
    item("模型管理…", #selector(models))
    item("快捷键…", #selector(shortcuts))
    item("我的技能…", #selector(mySkills))
    item("个人词典…", #selector(dictionary))
    item("使用与权限…", #selector(help))
    item("识别历史…", #selector(history))
    item("上次成稿…", #selector(result))
    menu.addItem(.separator())
    item("检查更新…", #selector(checkForUpdates))
    item("退出语记", #selector(quit))
    status.menu = menu
    keys.toggle = { [weak self] action in self?.trigger(action) }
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
    } else if !UserDefaults.standard.bool(forKey: OnboardingView.completionKey) {
      onboarding()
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
    if !flag {
      if !UserDefaults.standard.bool(forKey: OnboardingView.completionKey) { onboarding() }
      else if ModelLibrary.ready { ui.help() } else { models() }
    }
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
  func onboarding() { ui.onboarding() }
  @objc func showOnboarding() { ui.onboarding() }
  @objc func menuDictate() { toggle(.dictate) }
  @objc func menuTranslate() { toggle(.translate) }
  @objc func menuRewrite() { toggle(.rewrite) }
  @objc func dictionary() {
    edits.finish()
    ui.dictionary()
  }
  @objc func shortcuts() { ui.shortcuts() }
  @objc func mySkills() { ui.skills() }
  @objc func help() { ui.help() }
  @objc func history() {
    edits.finish()
    ui.history()
  }
  @objc func result() { ui.result() }
  @objc func checkForUpdates() { updates.check() }
  @objc func quit() { NSApp.terminate(nil) }
  func toggle(_ mode: VoiceMode) { trigger(.voice(mode)) }

  private func trigger(_ action: ShortcutAction) {
    guard !updates.relaunching else { return }
    if case .voice(let mode) = action { traceControl("toggle " + mode.rawValue) }
    if active != nil {
      finish()
      return
    }
    guard !busy else { return }
    guard ModelLibrary.ready else { models(); return }
    let origin = NSWorkspace.shared.frontmostApplication
    switch action {
    case .voice(let mode) where mode != .rewrite:
      if requireMicrophone() { startCapture(.voice(mode), in: origin) }
    case .voice:
      guard requireMicrophone(), requireAccessibility() else { return }
      let skills = keys.skills.skills
      prepareInput(in: origin, captureCaret: !skills.isEmpty) { [weak self] selection, caret in
        guard let self else { return }
        if skills.isEmpty && selection == nil {
          self.show(message: "请先选中可读取的文字")
          return
        }
        let purpose: CapturePurpose = skills.isEmpty ? .voice(.rewrite) : .command(skills)
        self.startCapture(purpose, in: origin, selection: selection, caret: caret)
      }
    case .skill(let id):
      guard let skill = keys.skills[id], requireAccessibility() else { return }
      prepareInput(in: origin, captureCaret: true) { [weak self] selection, caret in
        guard let self else { return }
        if let selection {
          self.runSkill(skill, selection: selection, app: origin?.bundleIdentifier ?? "")
        } else if self.requireMicrophone() {
          self.startCapture(.skill(skill), in: origin, caret: caret)
        }
      }
    }
  }

  private func requireMicrophone() -> Bool {
    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
      ui.help()
      allowMic()
      return false
    }
    return true
  }

  private func requireAccessibility() -> Bool {
    guard AXIsProcessTrusted() else {
      ui.help()
      allowAX()
      return false
    }
    return true
  }

  private func prepareInput(
    in origin: NSRunningApplication?, captureCaret: Bool, then: @escaping (RewriteSelection?, EditTarget?) -> Void
  ) {
    selectionTask = Task {
      let target = captureCaret ? EditTarget.capture(in: origin) : nil
      let selection: RewriteSelection?
      if let origin { selection = try? await EditTarget.captureSelection(in: origin) }
      else { selection = nil }
      selectionTask = nil
      guard !Task.isCancelled else {
        scheduleIdle()
        return
      }
      then(selection, target?.range?.length == 0 ? target : nil)
    }
  }

  private func startCapture(
    _ purpose: CapturePurpose, in origin: NSRunningApplication?,
    selection: RewriteSelection? = nil, caret: EditTarget? = nil
  ) {
    edits.finish()
    sleepJob?.invalidate()
    switch purpose {
    case .voice(let mode): overlay.show(.listening(mode))
    case .command: overlay.show(.listening(.rewrite, prompt: selection == nil ? "说出要用的技能" : nil))
    case .skill(let skill): overlay.show(.listening(.dictate, prompt: skill.name + " · 请说内容"))
    }
    traceControl("panel visible \(overlay.panel.isVisible) window \(overlay.panel.windowNumber)")
    CATransaction.flush()
    let s = Capture(purpose, origin: origin, vocab: lexicon.snapshot(app: origin?.bundleIdentifier ?? ""),
      selection: selection, caret: caret)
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
    var words = s.vocab.recognitionTerms(app: s.app, context: s.recognitionContext)
    if case .command(let skills) = s.purpose {
      words = Array(skills.prefix(12).map(\.name)) + words
    }
    let terms = words
    s.pipeline = Task {
      var all = try await previous?.value ?? []
      try Task.checkCancellation()
      if audio.contains(where: { abs($0) > 0.003 }) {
        let t = try await engine.read(audio, terms: terms)
        if !t.text.isEmpty { all.append(t) }
      }
      return all
    }
  }
  func finish() {
    guard let s = active else { return }
    active = nil
    meter?.invalidate()
    switch s.purpose {
    case .voice(.rewrite), .command: overlay.show(.rewriting)
    case .voice: overlay.show(.thinking)
    case .skill(let skill): overlay.show(.processing(skill.name + " · 生成中"))
    }
    render(s.id) {
      await withCheckedContinuation { continuation in self.mic.end { continuation.resume() } }
      try Task.checkCancellation()
      if let tail = s.stream.chunk(final: true) { self.enqueue(tail, s) }
      let parts = try await s.pipeline?.value ?? []
      try Task.checkCancellation()
      guard let primary = parts.max(by: { $0.text.count < $1.text.count }) else {
        throw VoiceError("没有听到清晰的人声。")
      }
      let sourceText = parts.map(\.text).joined(separator: " ")
      let names = Array(s.vocab.ranked(for: s.app, text: sourceText).prefix(64).map(\.word))
      let raw = Transcript(
        text: BilingualText.canonicalTerms(sourceText, terms: names), language: primary.language)
      switch s.purpose {
      case .command(let skills):
        let route = (try? await self.writer.matchSkill(raw.text, in: skills)) ?? .rewrite
        try Task.checkCancellation()
        try await self.apply(route, capture: s, instruction: raw.text, raw: sourceText)
      case .voice(.rewrite):
        try await self.rewrite(s, instruction: raw.text, raw: sourceText)
      case .voice(let mode):
        let record = self.lexicon.record(raw: sourceText, mode: mode, app: s.app)
        let text = try await self.writer.write(
          raw, mode: mode, hints: s.vocab.hints(app: s.app, text: raw.text))
        try await self.deliver(text, record: record, learn: mode)
      case .skill(let skill):
        try await self.generate(skill, input: raw.text, raw: sourceText, app: s.app, caret: s.caret)
      }
    }
  }

  private func render(_ id: UUID = UUID(), _ operation: @escaping () async throws -> Void) {
    working = id
    sleepJob?.invalidate()
    renderTask = Task {
      do { try await operation() }
      catch {
        guard working == id else { return }
        working = nil
        show(message: error.localizedDescription)
        scheduleIdle()
      }
    }
  }

  private func rewrite(_ capture: Capture, instruction: String, raw: String) async throws {
    guard let selection = capture.selection else { throw VoiceError("请先选中要改写的文字") }
    overlay.show(.rewriting)
    let record = lexicon.record(raw: raw, mode: .rewrite, app: capture.app)
    let text = try await writer.rewrite(selection.text, instruction: instruction)
    try await deliver(text, record: record, selection: selection)
  }

  private func apply(
    _ route: SkillRoute, capture: Capture, instruction: String, raw: String
  ) async throws {
    switch route {
    case .rewrite:
      try await rewrite(capture, instruction: instruction, raw: raw)
    case .missing:
      throw VoiceError("找不到这个技能")
    case .skills(let matches) where matches.count == 1:
      activate(matches[0], capture: capture)
    case .skills(let matches):
      var options: [(String, () -> Void)] = matches.map { skill in
        (skill.name, { [weak self] in self?.activate(skill, capture: capture) })
      }
      if capture.selection != nil {
        options.append(("普通改写", { [weak self] in
          self?.render { [weak self] in
            try await self?.rewrite(capture, instruction: instruction, raw: raw)
          }
        }))
      }
      options.append(("取消", { [weak self] in self?.cancel() }))
      overlay.choose(options)
    }
  }

  private func activate(_ skill: VoiceSkill, capture: Capture) {
    if let selection = capture.selection {
      runSkill(skill, selection: selection, app: capture.app)
    } else {
      working = nil
      startCapture(.skill(skill), in: capture.origin, caret: capture.caret)
    }
  }

  private func runSkill(_ skill: VoiceSkill, selection: RewriteSelection, app: String) {
    overlay.show(.processing(skill.name + " · 生成中"))
    render {
      try await self.generate(skill, input: selection.text, raw: selection.text,
        app: app, selection: selection)
    }
  }

  private func generate(
    _ skill: VoiceSkill, input: String, raw: String, app: String,
    selection: RewriteSelection? = nil, caret: EditTarget? = nil
  ) async throws {
    let record = lexicon.record(raw: raw, mode: .rewrite, app: app, skill: skill.name)
    let text = try await writer.runSkill(skill, on: input)
    try await deliver(text, record: record, selection: selection, caret: caret)
  }

  private func deliver(
    _ text: String, record: Int64?, selection: RewriteSelection? = nil, caret: EditTarget? = nil,
    learn: VoiceMode? = nil
  ) async throws {
    try Task.checkCancellation()
    if let record { lexicon.saveDraft(text, id: record) }
    lastResult = text
    notice = ""
    let delivery: DraftDelivery
    if let learn, learn != .rewrite {
      delivery = try await DraftDelivery.deliver(text)
    } else {
      delivery = try await DraftDelivery.deliver(
        text, to: selection?.target ?? caret, replacing: selection?.text)
    }
    try Task.checkCancellation()
    working = nil
    overlay.finish(delivery)
    if let learn, case .inserted(let target) = delivery, let record {
      edits.track(target, text, id: record, mode: learn, lexicon: lexicon)
    }
    scheduleIdle()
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
