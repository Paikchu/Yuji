import AVFoundation
import AppKit
import SwiftUI

private let traceControls = ProcessInfo.processInfo.environment["YUJI_TEST_CONTROLS"] == "1"
private func traceControl(_ text: String) { if traceControls { fputs(text + "\n", stderr) } }
private enum CapturePurpose {
  case voice(VoiceMode, Vocabulary)
  case command([VoiceSkill], files: [SkillFile] = [])
  case skill(VoiceSkill)
}

@MainActor private final class Capture {
  let id = UUID(), stream = AudioStream(), app: String
  let purpose: CapturePurpose
  var files: [SkillFile] {
    if case .command(_, let files) = purpose { return files }
    return []
  }
  var fileLabel: String {
    files.count == 1 ? files[0].url.lastPathComponent : "\(files.count) 个文件"
  }
  let origin: NSRunningApplication?
  let selection: RewriteSelection?
  let caret: EditTarget?
  var recognitionContext = ""
  lazy var recognitionTerms: Task<[String], Never> = {
    switch purpose {
    case .voice(_, let vocab):
      return Task.detached(priority: .userInitiated) { [app, recognitionContext] in
        vocab.recognitionTerms(app: app, context: recognitionContext)
      }
    case .command(let skills, _):
      return Task { skills.prefix(12).map(\.name) }
    case .skill:
      return Task { [] }
    }
  }()
  var segments: [Task<Void, Error>] = []
  var parts: [Transcript] = []

  func cancel() {
    for segment in segments { segment.cancel() }
  }

  init(
    _ purpose: CapturePurpose, origin: NSRunningApplication?,
    selection: RewriteSelection?, caret: EditTarget?
  ) {
    self.purpose = purpose
    self.origin = origin
    self.app = origin?.bundleIdentifier ?? ""
    self.selection = selection
    self.caret = caret
  }
}

@MainActor final class VoiceApp: NSObject, NSApplicationDelegate, NSMenuDelegate, ObservableObject {
  let speech = SpeechEngine(), writer = Writer(), keys = Hotkeys(), mic = Microphone()
  private(set) lazy var lexicon = Lexicon()
  private(set) lazy var clipboard = ClipboardManager()
  lazy var clipboardPanel = ClipboardPanelController(manager: clipboard)
  lazy var overlay = VoiceOverlay()
  private lazy var filePanel: FileTaskPanel = {
    let panel = FileTaskPanel()
    overlay.willShow = { [weak panel] frame in panel?.avoidOverlap(with: frame) }
    return panel
  }()
  lazy var ui = Windows(owner: self)
  let modelSettings = ModelSettings()
  lazy var updates = AppUpdates(owner: self)
  private var status: NSStatusItem!, meter: Timer?, speechSleepJob: Timer?, writerSleepJob: Timer?, permissionTimer: Timer?
  private var warmTask: Task<Void, Never>?
  private var active: Capture?, working: UUID?
  private var finishingCapture: Capture?
  private var selectionTask: Task<Void, Never>?
  private var renderTask: Task<Void, Never>?
  private let edits = CorrectionTracker()
  private var keysInstalled = false
  @Published private(set) var microphoneAllowed = false
  @Published private(set) var accessibilityAllowed = false
  @Published var permissionsReady = false
  private var statusVoiceItems: [NSMenuItem] = []
  private var statusClipboardItem: NSMenuItem?
  private var statusUpdateItem: NSMenuItem?
  private var foregroundBusy: Bool { modelSettings.running || selectionTask != nil || active != nil || working != nil }
  var busy: Bool { foregroundBusy || keys.skills.isPreparing }
  private var recentFileItem: NSMenuItem?
  private var recentFiles: [URL] = []
  func applicationDidFinishLaunching(_ notification: Notification) {
    // An update from an older version can leave a temporary draft pasteboard.
    if let name = UserDefaults.standard.string(forKey: "updateDraftHandoff") {
      if name.hasPrefix("local.yuji.upgrade.") { NSPasteboard(name: .init(name)).releaseGlobally() }
      UserDefaults.standard.removeObject(forKey: "updateDraftHandoff")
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
    statusVoiceItems = [
      item("开始听写", #selector(menuDictate)),
      item("中英互译", #selector(menuTranslate)),
      item("语音改写与技能", #selector(menuRewrite)),
    ]
    menu.addItem(.separator())
    statusClipboardItem = item("快速粘贴", #selector(menuClipboard))
    menu.addItem(.separator())
    recentFileItem = item("在 Finder 中显示上次结果", #selector(revealLastFile))
    recentFileItem?.isHidden = true
    keys.skills.didFinishPreparing = { [weak self] in self?.scheduleIdle() }
    ScriptPackageManager.shared.onDownload = { [weak self] name, fraction in
      guard let self else { return }
      filePanel.packageDownload(name: name, fraction: fraction)
      if overlay.panel.isVisible && filePanel.running == nil {
        filePanel.avoidOverlap(with: overlay.panel.frame)
      }
    }
    ScriptPackageManager.shared.onDownloadEnd = { [weak self] in self?.filePanel.packageDownloadEnded() }
    item("脚本扩展…", #selector(showPackages))
    let settingsItem = item("设置…", #selector(showSettings))
    settingsItem.keyEquivalent = ","
    statusUpdateItem = item("检查更新…", #selector(checkForUpdates))
    item("退出语记", #selector(quit))
    menu.autoenablesItems = false
    menu.delegate = self
    keys.bindingsChanged = { [weak self] in self?.refreshStatusMenu() }
    refreshStatusMenu()
    status.menu = menu
    ClipboardTransaction.onIgnoreChangeCount = { [weak clipboard] count in
      clipboard?.ignoreChangeCount(count)
    }
    ClipboardTransaction.onSuppressChanged = { [weak clipboard] suppressed, count in
      clipboard?.setSuppressed(suppressed, currentChangeCount: count)
    }
    lexicon.onCorrection = { [weak clipboard] recordID, corrected in
      clipboard?.updateVoiceEntry(recognitionID: recordID, text: corrected)
    }
    clipboard.onNotice = { [weak self] message in
      self?.overlay.showNotice(message)
    }
    clipboard.startMonitoring()
    keys.toggle = { [weak self] action in self?.trigger(action) }
    keys.cancel = { [weak self] in
      guard let self else { return false }
      // Use the panel's window-local Escape handling, including IME composition.
      if self.clipboardPanel.isVisible { return false }
      guard self.foregroundBusy, !self.modelSettings.running else { return false }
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
    } else {
      let defaults = UserDefaults.standard
      let firstLaunch = !defaults.bool(forKey: "hasLaunched")
        && !defaults.bool(forKey: "onboardingCompleted")
        && !FileManager.default.fileExists(atPath: Lexicon.storageURL.path)
      defaults.set(true, forKey: "hasLaunched")
      if firstLaunch {
        ui.onboarding()
      } else if !ModelLibrary.ready {
        ui.settings(.models)
      } else if !permissionsReady {
        ui.settings(.permissions)
      }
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
  func menuNeedsUpdate(_ menu: NSMenu) {
    guard menu === status?.menu else { return }
    refreshStatusMenu()
  }

  private func refreshStatusMenu() {
    guard statusVoiceItems.count == 3 else { return }
    let bindings = keys.bindings
    let recording = active != nil
    let canStart = !foregroundBusy && !updates.relaunching
    func label(_ title: String, _ shortcut: String?) -> String {
      shortcut.map { title + "　" + $0 } ?? title
    }
    statusVoiceItems[0].title = recording ? "完成录音" : label("开始听写", bindings.dictate.title)
    statusVoiceItems[0].isEnabled = (recording || canStart) && !updates.relaunching
    statusVoiceItems[1].title = label("中英互译", bindings.translate.title)
    statusVoiceItems[2].title = label("语音改写与技能", bindings.rewrite?.title)
    for item in statusVoiceItems.dropFirst() { item.isEnabled = canStart }
    statusClipboardItem?.title = label("快速粘贴", bindings.clipboard?.title)
    statusClipboardItem?.isEnabled = !updates.relaunching
    statusUpdateItem?.isEnabled = canStart && !keys.skills.isPreparing
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    edits.finish()
    clipboard.stopMonitoring()
    clipboardPanel.close(restoreFocus: false)
    selectionTask?.cancel()
    renderTask?.cancel()
    cancelCapture()
    return .terminateNow
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    if sender.activationPolicy() == .regular {
      ui.settings()
      return false
    }
    if !flag { ui.settings(ModelLibrary.ready ? .permissions : .models) }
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
    let micAllowed = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    if micAllowed != microphoneAllowed { microphoneAllowed = micAllowed }
    if trusted != accessibilityAllowed { accessibilityAllowed = trusted }
    let ready = keyStatus && micAllowed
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
  func prepareForModelRemoval(role: ModelRole? = nil) async {
    let pending = warmTask
    warmTask = nil
    pending?.cancel()
    await pending?.value
    if role == nil || role == .speech {
      await speech.releaseModels()
    }
    if role == nil || role == .writer {
      await writer.releaseModels()
    }
  }
  private var shouldEagerWarmWriter: Bool {
    MemoryProfile.shared.shouldEagerWarmWriter(
      modelBytes: ModelLibrary.installedBytes(in: ModelLibrary.directory(.writer)))
  }
  func modelsDidChange() {
    warm()
    if !permissionsReady { ui.settings(.permissions) }
  }
  private func warm() {
    guard ModelLibrary.ready else { return }
    warmTask?.cancel()
    let warmWriter = shouldEagerWarmWriter
    warmTask = Task {
      try? await speech.warm()
      if !Task.isCancelled && warmWriter {
        try? await writer.warm()
      }
      if !Task.isCancelled { scheduleIdle() }
    }
  }
  private func scheduleIdle() {
    updates.resumeIfIdle()
    speechSleepJob?.invalidate()
    writerSleepJob?.invalidate()
    let profile = MemoryProfile.shared
    writerSleepJob = Timer.scheduledTimer(withTimeInterval: profile.writerIdleSeconds, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, !self.busy else { return }
        Task { await self.writer.releaseModels() }
      }
    }
    speechSleepJob = Timer.scheduledTimer(withTimeInterval: profile.speechIdleSeconds, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, !self.busy else { return }
        Task { await self.speech.releaseModels() }
      }
    }
  }
  @objc private func revealLastFile() {
    let existing = recentFiles.filter { FileManager.default.fileExists(atPath: $0.path) }
    guard !existing.isEmpty else {
      recentFileItem?.isHidden = true
      show(message: "上次的结果已移动或删除")
      return
    }
    NSWorkspace.shared.activateFileViewerSelecting(existing)
  }

  @objc func showSettings() { ui.settings() }
  @objc func showPackages() { ui.settings(.packages) }
  @objc func menuDictate() { toggle(.dictate) }
  @objc func menuTranslate() { toggle(.translate) }
  @objc func menuRewrite() { toggle(.rewrite) }
  @objc func menuClipboard() { clipboardPanel.toggle() }
  func finishEdits() { edits.finish() }
  @objc func checkForUpdates() { updates.check() }
  @objc func quit() { NSApp.terminate(nil) }
  func toggle(_ mode: VoiceMode) { trigger(.voice(mode)) }

  private func trigger(_ action: ShortcutAction) {
    guard !updates.relaunching else { return }
    if case .clipboard = action {
      clipboardPanel.toggle()
      return
    }
    if case .voice(let mode) = action { traceControl("toggle " + mode.rawValue) }
    if active != nil {
      finish()
      return
    }
    guard !foregroundBusy else { return }
    let origin = NSWorkspace.shared.frontmostApplication
    if case .skill(let id) = action, let skill = keys.skills[id] {
      if let reason = keys.skills.unavailableReason(skill) { show(message: reason); return }
      if skill.input == .file {
        guard requireAccessibility() else { return }
        prepareFiles(in: origin, shortcut: skill)
        return
      }
    }
    guard ModelLibrary.ready else { ui.settings(.models); return }
    switch action {
    case .voice(let mode) where mode != .rewrite:
      if requireMicrophone() {
        let vocab = lexicon.snapshot(app: origin?.bundleIdentifier ?? "")
        startCapture(.voice(mode, vocab), in: origin)
      }
    case .voice:
      guard requireMicrophone(), requireAccessibility() else { return }
      if origin?.bundleIdentifier == "com.apple.finder" {
        prepareFiles(in: origin)
      } else {
        prepareVoiceCommand(in: origin)
      }
    case .skill(let id):
      guard let skill = keys.skills[id], requireAccessibility() else { return }
      prepareInput(in: origin, captureCaret: true) { [weak self] selection, caret in
        guard let self else { return }
        if let selection {
          self.runSkill(skill, selection: selection, app: origin?.bundleIdentifier ?? "", targetApp: origin)
        } else if self.requireMicrophone() {
          self.startCapture(.skill(skill), in: origin, caret: caret)
        }
      }
    case .clipboard:
      break
    }
  }

  private func prepareFiles(in origin: NSRunningApplication?, shortcut: VoiceSkill? = nil) {
    selectionTask = Task { [weak self] in
      let selection = await FinderSelection.capture(in: origin)
      guard let self, !Task.isCancelled else { return }
      switch selection {
      case .files(let paths):
        let files = await FileBatch.snapshot(paths)
        guard !Task.isCancelled else { return }
        selectionTask = nil
        guard !files.isEmpty, NSWorkspace.shared.frontmostApplication == origin else {
          show(message: "Finder 选区已变化，请重新选择文件")
          return
        }
        if let shortcut {
          runFiles(files, skill: shortcut, request: "")
        } else {
          let skills = keys.skills.editorSkills.filter { $0.input == .file }
          startCapture(.command(skills, files: files), in: origin)
        }
      case .unavailable(let reason):
        selectionTask = nil
        show(message: reason)
      case nil:
        selectionTask = nil
        if shortcut != nil { show(message: "请先在 Finder 中选中文件") }
        else { prepareVoiceCommand(in: origin) }
      }
    }
  }

  private func prepareVoiceCommand(in origin: NSRunningApplication?) {
    let skills = keys.skills.editorSkills
    prepareInput(in: origin, captureCaret: !skills.isEmpty) { [weak self] selection, caret in
      guard let self else { return }
      if skills.isEmpty && selection == nil {
        self.show(message: "请先选中可读取的文字")
        return
      }
      self.startCapture(.command(skills), in: origin, selection: selection, caret: caret)
    }
  }

  private func requireMicrophone() -> Bool {
    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
      ui.settings(.permissions)
      allowMic()
      return false
    }
    return true
  }

  private func requireAccessibility() -> Bool {
    guard AXIsProcessTrusted() else {
      ui.settings(.permissions)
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
      guard !Task.isCancelled else { return }
      selectionTask = nil
      then(selection, target?.range?.length == 0 ? target : nil)
    }
  }

  private func startCapture(
    _ purpose: CapturePurpose, in origin: NSRunningApplication?,
    selection: RewriteSelection? = nil, caret: EditTarget? = nil
  ) {
    edits.finish()
    speechSleepJob?.invalidate()
    writerSleepJob?.invalidate()
    let s = Capture(purpose, origin: origin, selection: selection, caret: caret)
    switch purpose {
    case .voice(let mode, _): overlay.show(.listening(mode))
    case .command(_, let files) where !files.isEmpty:
      overlay.show(.listening(.rewrite, prompt: s.fileLabel))
    case .command:
      let hint = selection == nil ? "说出要做的事和内容" : "说出技能或改写要求"
      overlay.show(.listening(.rewrite, hint: hint))
    case .skill(let skill): overlay.show(.listening(.dictate, prompt: skill.name + " · 请说内容"))
    }
    traceControl("panel visible \(overlay.panel.isVisible) window \(overlay.panel.windowNumber)")
    CATransaction.flush()
    active = s
    overlay.bar.sampleProvider = { [weak s] in
      guard let bands = s?.stream.meterBands() else { return .silent }
      return VoiceSample(level: bands.level, low: bands.low, mid: bands.mid, high: bands.high)
    }
    mic.begin(s.stream) { [weak self, weak s] error in
      guard let error else { return }
      DispatchQueue.main.async {
        guard let self, let s, self.active === s else { return }
        self.cancel()
        self.show(message: error.localizedDescription)
      }
    }
    if case .voice = purpose {
      s.recognitionContext = EditTarget.capture(in: origin)?.precedingText ?? ""
    }
    warmTask?.cancel()
    let warmWriter = shouldEagerWarmWriter
    warmTask = Task {
      try? await speech.warm()
      if !Task.isCancelled && warmWriter {
        try? await writer.warm()
      }
    }
    meter = Timer(timeInterval: 0.1, repeats: true) { [weak self, weak s] _ in
      MainActor.assumeIsolated {
        guard let self, let s else { return }
        if let audio = s.stream.chunk(final: false) { self.enqueue(audio, s) }
      }
    }
    RunLoop.main.add(meter!, forMode: .common)
  }
  private func enqueue(_ audio: [Float], _ s: Capture) {
    let previous = s.segments.last
    let engine = speech
    let terms = s.recognitionTerms
    s.segments.append(Task {
      try await previous?.value
      try Task.checkCancellation()
      let transcript = try await engine.read(audio, terms: terms.value)
      try Task.checkCancellation()
      if !transcript.text.isEmpty { s.parts.append(transcript) }
    })
  }
  func finish() {
    guard let s = active else { return }
    active = nil
    finishingCapture = s
    meter?.invalidate()
    overlay.bar.sampleProvider = nil
    switch s.purpose {
    case .command(_, let files) where !files.isEmpty:
      filePanel.start(s.id, name: "识别指令", input: s.fileLabel, screen: overlay.panel.screen,
                      from: overlay.fileHandoff) { [weak self] in self?.cancel() }
      overlay.hide()
    case .command: overlay.show(.rewriting)
    case .voice, .skill: overlay.show(.thinking)
    }
    render(s.id) {
      defer { if self.finishingCapture === s { self.finishingCapture = nil } }
      try Task.checkCancellation()
      await withCheckedContinuation { continuation in self.mic.end { continuation.resume() } }
      try Task.checkCancellation()
      if let tail = s.stream.chunk(final: true) { self.enqueue(tail, s) }
      let total = s.segments.count
      self.overlay.bar.reach(.recognizing(completed: 0, total: total))
      for (index, segment) in s.segments.enumerated() {
        try await segment.value
        try Task.checkCancellation()
        self.overlay.bar.reach(.recognizing(completed: index + 1, total: total))
      }
      let raw = try Transcript.joined(s.parts)
      self.overlay.bar.reach(.composing)
      let sourceText = raw.text
      switch s.purpose {
      case .command(let skills, _):
        let context: SkillContext = !s.files.isEmpty ? .file : (s.selection != nil ? .text : .speech)
        if !s.files.isEmpty {
          self.filePanel.beginFile(s.id, name: "匹配指令", input: s.fileLabel, index: 1, total: 1)
        }
        let route = try await self.writer.command(raw.text, in: skills, context: context)
        try Task.checkCancellation()
        try await self.apply(route, capture: s, instruction: raw.text, raw: sourceText)
      case .voice(let mode, let vocab):
        let record = self.lexicon.record(raw: sourceText, mode: mode, app: s.app)
        let hints = vocab.hints(app: s.app, text: raw.text, includeManual: mode == .dictate)
        let text = try await self.writer.draft(raw, mode: mode, hints: hints)
        try await self.deliver(text, record: record, learn: mode, voiceMode: mode, targetApp: s.origin)
      case .skill(let skill):
        try await self.generate(
          skill, input: raw.text, raw: sourceText, app: s.app, caret: s.caret, targetApp: s.origin)
      }
    }
  }

  private func render(_ id: UUID = UUID(), _ operation: @escaping () async throws -> Void) {
    working = id
    speechSleepJob?.invalidate()
    writerSleepJob?.invalidate()
    renderTask = Task {
      do { try await operation() }
      catch {
        guard working == id else { return }
        working = nil
        if filePanel.running == id {
          if let empty = error as? EmptyFileResult {
            filePanel.finish(id, .empty(empty.localizedDescription))
          } else {
            filePanel.finish(id, error is CancellationError ? .cancelled : .failed(error.localizedDescription))
          }
        } else {
          show(message: error.localizedDescription)
        }
        scheduleIdle()
      }
    }
  }

  private func rewrite(_ capture: Capture, instruction: String, raw: String) async throws {
    guard let selection = capture.selection else { throw VoiceError("请先选中要改写的文字") }
    overlay.show(.rewriting)
    overlay.bar.reach(.composing)
    let record = lexicon.record(raw: raw, mode: .rewrite, app: capture.app)
    let text = try await writer.rewrite(selection.text, instruction: instruction)
    try Task.checkCancellation()
    try await deliver(
      text, record: record, selection: selection, voiceMode: .rewrite, targetApp: capture.origin)
  }

  private func apply(
    _ route: SkillRoute, capture: Capture, instruction: String, raw: String
  ) async throws {
    switch route {
    case .rewrite:
      if !capture.files.isEmpty { throw VoiceError("未执行文件操作，请直接说出处理要求") }
      try await rewrite(capture, instruction: instruction, raw: raw)
    case .missing:
      guard !capture.files.isEmpty else { throw VoiceError("找不到这个技能") }
      runFiles(capture.files, skill: nil, request: raw, id: capture.id)
    case .inline(let skill, let material):
      if skill.input == .file { activate(skill, capture: capture, request: raw); return }
      try await generate(skill, input: material, raw: raw, app: capture.app,
        caret: capture.caret, targetApp: capture.origin)
    case .skills(let matches) where matches.count == 1:
      activate(matches[0], capture: capture, request: raw)
    case .skills(let matches):
      var options: [(String, () -> Void)] = matches.map { skill in
        (skill.name, { [weak self] in self?.activate(skill, capture: capture, request: raw) })
      }
      if capture.selection != nil {
        options.append(("普通改写", { [weak self] in
          self?.render { [weak self] in
            try await self?.rewrite(capture, instruction: instruction, raw: raw)
          }
        }))
      }
      options.append(("取消", { [weak self] in self?.cancel() }))
      let screen = capture.files.isEmpty ? nil : filePanel.screen
      if !capture.files.isEmpty { filePanel.dismissForChoice(capture.id) }
      overlay.choose(options, on: screen)
    }
  }

  private func activate(_ skill: VoiceSkill, capture: Capture, request: String) {
    if let reason = keys.skills.unavailableReason(skill) {
      working = nil
      if filePanel.running == capture.id { filePanel.finish(capture.id, .failed(reason)) }
      else { show(message: reason) }
      scheduleIdle()
      return
    }
    if skill.input == .file {
      runFiles(capture.files, skill: skill, request: request, id: capture.id)
    } else if let selection = capture.selection {
      runSkill(skill, selection: selection, app: capture.app, targetApp: capture.origin)
    } else {
      working = nil
      startCapture(.skill(skill), in: capture.origin, caret: capture.caret)
    }
  }

  private func runFiles(_ files: [SkillFile], skill: VoiceSkill?, request: String, id: UUID = UUID()) {
    guard let first = files.first else {
      working = nil
      show(message: "请先在 Finder 中选中文件")
      scheduleIdle()
      return
    }
    let name = skill?.name ?? "文件处理"
    let instruction = skill?.instruction ?? request
    if filePanel.running != id {
      let screen = overlay.panel.isVisible ? overlay.panel.screen : nil
      overlay.hide()
      filePanel.start(id, name: name, input: first.url.lastPathComponent, screen: screen) { [weak self] in
        self?.cancel()
      }
    }
    render(id) {
      let existing: FileProgram?
      if let skill {
        if let reason = self.keys.skills.unavailableReason(skill) { throw VoiceError(reason) }
        if let source = skill.pythonScript {
          existing = .python(try PythonScript(source, instruction: instruction))
        } else if let source = skill.imageScript {
          existing = .image(try ImageScript(source, instruction: instruction))
        } else { throw VoiceError("请先在「我的技能」中生成功能") }
      } else { existing = nil }
      let writer = self.writer
      let many = FileScriptLoop.combines(instruction)
      let inputTypes = FileBatch.inputTypes(files)
      let panel = self.filePanel
      let result = await FileBatch.run(files: files, instruction: instruction, existing: existing,
        generate: { feedback in
          try await writer.pythonSource(instruction, many: many, inputTypes: inputTypes, feedback: feedback)
        }, attempt: { [weak panel] round, limit in
          panel?.preparing(id, attempt: round, limit: limit, count: files.count)
        }, begin: { [weak panel] input, index, total in
          panel?.beginFile(id, name: name, input: input, index: index, total: total)
        }, progress: { [weak panel] stage in panel?.update(id, stage: stage) })
      guard self.working == id else { return }
      self.lexicon.recordFileTask(request: request, instruction: instruction, skill: skill?.name,
        script: result.program?.code, isPython: result.program?.isPython ?? true,
        summary: result.historySummary, canSave: result.canSaveSkill, audit: result.auditSummary)
      let urls = result.outputs.map(\.url)
      if !urls.isEmpty {
        self.recentFiles = urls
        self.recentFileItem?.isHidden = false
      }
      let outcome: FileTaskPanel.Outcome
      if let stopped = result.stopped { outcome = .failed(stopped) }
      else if result.cancelled && urls.isEmpty { outcome = .cancelled }
      else if result.successful, let output = result.outputs.first, urls.count == 1 {
        let size = ByteCountFormatter.string(fromByteCount: Int64(output.bytes), countStyle: .file)
        outcome = .saved(file: output.url.lastPathComponent, size: size)
      } else if (files.count == 1 || result.combined), let error = result.failures.first {
        outcome = result.emptyCount > 0 ? .empty(error) : .failed(error)
      } else { outcome = .batch(result.summary, hasFailures: !result.successful) }
      self.filePanel.finish(id, outcome)
      // Only reveal the results if the user still has this exact selection in Finder.
      if !urls.isEmpty, !result.cancelled,
        case .files(let paths) = await FinderSelection.capture(in: NSWorkspace.shared.frontmostApplication),
        paths == files.map({ $0.url.path }), !Task.isCancelled, self.working == id {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
      }
      if self.working == id {
        self.working = nil
        self.scheduleIdle()
      }
    }
  }

  private func runSkill(
    _ skill: VoiceSkill, selection: RewriteSelection, app: String,
    targetApp: NSRunningApplication? = nil
  ) {
    overlay.show(.processing(skill.name + " · 生成中"))
    render {
      try await self.generate(skill, input: selection.text, raw: selection.text,
        app: app, selection: selection, targetApp: targetApp)
    }
  }

  private func generate(
    _ skill: VoiceSkill, input: String, raw: String, app: String,
    selection: RewriteSelection? = nil, caret: EditTarget? = nil,
    targetApp: NSRunningApplication? = nil
  ) async throws {
    if let reason = keys.skills.unavailableReason(skill) { throw VoiceError(reason) }
    let record = lexicon.record(raw: raw, mode: .rewrite, app: app, skill: skill.name)
    let clipboardVersion = NSPasteboard.general.changeCount
    let text = try await writer.runSkill(skill, on: input)
    try await deliver(
      text, record: record, selection: selection, caret: caret,
      voiceMode: .rewrite, skillName: skill.name, targetApp: targetApp,
      skillClipboardVersion: clipboardVersion)
  }

  private func deliver(
    _ text: String, record: Int64?, selection: RewriteSelection? = nil, caret: EditTarget? = nil,
    learn: VoiceMode? = nil, voiceMode: VoiceMode, skillName: String? = nil,
    targetApp: NSRunningApplication? = nil, skillClipboardVersion: Int? = nil
  ) async throws {
    try Task.checkCancellation()
    if let record { lexicon.saveDraft(text, id: record) }
    overlay.bar.reach(.delivering)
    let delivery: DraftDelivery
    if let skillClipboardVersion {
      delivery = try await DraftDelivery.deliverSkill(
        text, to: caret, replacing: selection, clipboardVersion: skillClipboardVersion)
    } else if let learn, learn != .rewrite {
      delivery = try await DraftDelivery.deliver(text)
    } else if let selection {
      delivery = try await DraftDelivery.deliver(text, replacing: selection)
    } else {
      delivery = try await DraftDelivery.deliver(text, to: caret)
    }
    try Task.checkCancellation()
    let unchanged: Bool
    if case .unchanged = delivery { unchanged = true } else { unchanged = false }
    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !unchanged {
      clipboard.recordVoice(
        text: text,
        mode: voiceMode,
        skill: skillName,
        targetAppBundleID: targetApp?.bundleIdentifier ?? "",
        targetAppName: targetApp?.localizedName ?? "",
        recognitionID: record)
    }
    working = nil
    overlay.finish(delivery)
    if let learn, case .inserted(let target) = delivery, let record {
      edits.track(target, text, id: record, mode: learn, lexicon: lexicon)
    }
    scheduleIdle()
  }

  private func cancelCapture() {
    warmTask?.cancel()
    active?.cancel()
    finishingCapture?.cancel()
    if active != nil || finishingCapture != nil { mic.end() }
    active = nil
    finishingCapture = nil
  }

  func cancel() {
    if let id = working, filePanel.running == id {
      renderTask?.cancel()
      if finishingCapture?.id == id {
        cancelCapture()
        working = nil
        filePanel.finish(id, .cancelled)
        scheduleIdle()
      }
      return
    }
    selectionTask?.cancel()
    selectionTask = nil
    renderTask?.cancel()
    cancelCapture()
    working = nil
    meter?.invalidate()
    overlay.bar.sampleProvider = nil
    overlay.hide()
    scheduleIdle()
  }
  private func show(message: String) {
    overlay.showNotice(message)
  }
}
