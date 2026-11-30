import AppKit
import Sparkle

@MainActor final class AppUpdates: NSObject, SPUUpdaterDelegate {
  unowned let owner: VoiceApp
  private var job: Task<Void, Never>?
  private var ready: UpdateCatalog?
  private var sparkle: SPUStandardUpdaterController?
  private var deferredInstall: (() -> Void)?
  private(set) var relaunching = false
  private var panel: NSPanel?
  private var progressLabel: NSTextField?
  private let catalogURL = URL(
    string: "https://github.com/Paikchu/Yuji/releases/latest/download/Yuji-update.json")!

  init(owner: VoiceApp) { self.owner = owner }

  func check() {
    if let sparkle, sparkle.updater.sessionInProgress {
      sparkle.checkForUpdates(nil)
      return
    }
    if job != nil {
      panel?.makeKeyAndOrderFront(nil)
      return
    }
    guard !owner.busy else {
      inform("请先结束本次录音", "成稿完成后即可检查更新。")
      return
    }
    showProgress("正在检查新版本…")
    job = Task {
      defer {
        job = nil
        panel?.orderOut(nil)
      }
      do {
        let (bytes, response) = try await UpdateNetwork.session.data(from: catalogURL)
        try UpdateNetwork.check(response)
        guard let base64 = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
          let key = Data(base64Encoded: base64)
        else { throw VoiceError("缺少更新公钥。") }
        let record = try UpdateCatalog.verified(bytes, key: key)
        let current =
          Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        guard record.version.compare(current, options: .numeric) == .orderedDescending else {
          try Task.checkCancellation()
          panel?.orderOut(nil)
          inform("已是最新版本", "当前安装的是语记 \(current)。")
          return
        }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        guard
          record.minimumSystemVersion.compare(
            "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)", options: .numeric)
            != .orderedDescending
        else {
          throw VoiceError("语记 \(record.version) 需要 macOS \(record.minimumSystemVersion) 或以上。")
        }
        progressLabel?.stringValue = "发现 \(record.version)，正在核对本机模型…"
        _ = try await UpdateModels.shared.prepare(
          record.models, source: ModelLocation.active(), release: record.release,
          approve: { [weak self] size in
            guard self != nil else { return false }
            let alert = NSAlert()
            alert.messageText = "本次更新需要补充模型"
            alert.informativeText =
              "需要下载 \(ByteCountFormatter.string(fromByteCount:size,countStyle:.file))。完成后仍可离线使用。"
            alert.addButton(withTitle: "下载并继续")
            alert.addButton(withTitle: "稍后")
            return alert.runModal() == .alertFirstButtonReturn
          }, status: { [weak self] text in self?.progressLabel?.stringValue = text })
        try Task.checkCancellation()
        ready = record
        if sparkle == nil {
          let controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
          try controller.updater.start()
          sparkle = controller
        }
        panel?.orderOut(nil)
        sparkle?.checkForUpdates(nil)
      } catch {
        if Task.isCancelled || error is CancellationError { return }
        panel?.orderOut(nil)
        inform("未能完成更新检查", error.localizedDescription)
      }
    }
  }

  func feedURLString(for updater: SPUUpdater) -> String? {
    ready?.release.appendingPathComponent("appcast.xml").absoluteString
  }
  func updater(
    _ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck
  ) throws {
    guard let ready, item.versionString == ready.version, item.displayVersionString == ready.version
    else {
      throw VoiceError("更新目录与已准备的版本不一致，请重新检查更新。")
    }
  }
  func updater(
    _ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
    untilInvokingBlock installHandler: @escaping () -> Void
  ) -> Bool {
    if owner.busy {
      deferredInstall = installHandler
      return true
    }
    relaunching = true
    return false
  }
  func resumeIfIdle() {
    guard !owner.busy, let install = deferredInstall else { return }
    deferredInstall = nil
    relaunching = true
    install()
  }
  func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
    relaunching = true
    guard !owner.lastResult.isEmpty else { return }
    let name = "local.yuji.upgrade." + UUID().uuidString
    let board = NSPasteboard(name: .init(name))
    if board.setString(owner.lastResult, forType: .string) {
      UserDefaults.standard.set(name, forKey: "updateDraftHandoff")
    }
  }
  func updater(
    _ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?
  ) {
    if error != nil {
      relaunching = false
      deferredInstall = nil
    }
  }

  @objc private func cancelPreparation() {
    job?.cancel()
    panel?.orderOut(nil)
  }
  private func inform(_ title: String, _ detail: String) {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    alert.addButton(withTitle: "好")
    NSApp.activate(ignoringOtherApps: true)
    alert.runModal()
  }
  private func showProgress(_ text: String) {
    if panel == nil {
      let window = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 410, height: 110), styleMask: [.titled],
        backing: .buffered, defer: false)
      window.title = "语记更新"
      window.isReleasedWhenClosed = false
      let label = NSTextField(labelWithString: text)
      label.lineBreakMode = .byTruncatingMiddle
      let spinner = NSProgressIndicator()
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.startAnimation(nil)
      let row = NSStackView(views: [spinner, label])
      row.spacing = 10
      let cancel = NSButton(title: "取消", target: self, action: #selector(cancelPreparation))
      cancel.keyEquivalent = "\u{1b}"
      guard let content = window.contentView else { return }
      for view in [row, cancel] as [NSView] {
        view.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(view)
      }
      NSLayoutConstraint.activate([
        row.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
        row.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -20),
        row.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
        cancel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
        cancel.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
      ])
      progressLabel = label
      panel = window
      window.center()
    }
    progressLabel?.stringValue = text
    panel?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
}
