import AppKit
import Sparkle

@MainActor final class AppUpdates: NSObject, SPUUpdaterDelegate {
  unowned let owner: VoiceApp
  private let driver = UpdateUserDriver(hostBundle: .main, delegate: nil)
  private lazy var updater = SPUUpdater(
    hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
  private var deferredInstall: (() -> Void)?
  private var committed = false
  private(set) var relaunching = false

  init(owner: VoiceApp) { self.owner = owner }

  func check() {
    if updater.sessionInProgress {
      driver.showUpdateInFocus()
      return
    }
    guard !owner.busy else {
      inform("语记正在工作", "当前操作完成后即可检查更新。")
      return
    }
    do {
      try updater.start()
      updater.checkForUpdates()
    } catch {
      inform("无法启动更新检查", error.localizedDescription)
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
    committed = true
    relaunching = true
  }
  func updater(
    _ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?
  ) {
    deferredInstall = nil
    if error != nil { committed = false }
    relaunching = committed
  }

  private func inform(_ title: String, _ detail: String) {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    alert.addButton(withTitle: "好")
    NSApp.activate(ignoringOtherApps: true)
    alert.runModal()
  }
}

@MainActor private final class UpdateUserDriver: SPUStandardUserDriver {
  override func showUpdateNotFoundWithError(
    _ error: Error, acknowledgement: @escaping () -> Void
  ) {
    let original = error as NSError
    guard let reason = original.userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber,
      reason.int32Value == SPUNoUpdateFoundReason.onNewerThanLatestVersion.rawValue,
      let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    else {
      super.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement)
      return
    }
    var info = original.userInfo
    info[NSLocalizedDescriptionKey] = "暂无可用更新"
    info[NSLocalizedRecoverySuggestionErrorKey] = "你正在使用语记 \(version)，当前版本比公开发布的版本更新。"
    let notice = NSError(domain: original.domain, code: original.code, userInfo: info)
    super.showUpdateNotFoundWithError(notice, acknowledgement: acknowledgement)
  }

  override func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
    var failure = error as NSError
    if failure.domain == SUSparkleErrorDomain, failure.code == SUError.appcastParseError.rawValue {
      var details = failure.userInfo
      details[NSLocalizedDescriptionKey] = "无法验证更新目录的格式或签名。请稍后重新检查。"
      failure = NSError(domain: failure.domain, code: failure.code, userInfo: details)
    }
    super.showUpdaterError(failure, acknowledgement: acknowledgement)
  }
}
