import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Combine
import Foundation
import ImageIO

enum ClipboardFilter: String, CaseIterable, Identifiable {
  case all = "全部"
  case voice = "语记语音"
  case formatted = "平台格式"
  case images = "图片"
  case files = "文件"
  case pinned = "已置顶"

  var id: Self { self }
}

@MainActor final class ClipboardManager: ObservableObject {
  private enum Keys {
    static let captureSystem = "clipboardCaptureSystem"
    static let captureVoice = "clipboardCaptureVoice"
    static let paused = "clipboardCapturePaused"
    static let ignoredApps = "clipboardIgnoredApps"
    static let historyLimit = "clipboardHistoryLimit"
  }

  private static let maxRepresentationBytes = 24 * 1024 * 1024
  private static let maxEntryBytes = 40 * 1024 * 1024
  private static let redundantTiffThreshold = 4 * 1024 * 1024
  private static let sourceType = NSPasteboard.PasteboardType("org.nspasteboard.source")

  let store: ClipboardStore
  private let board: NSPasteboard
  private let defaults: UserDefaults
  private let iconCache = NSCache<NSString, NSImage>()
  private var storeSink: AnyCancellable?

  @Published var captureSystemClipboard: Bool {
    didSet {
      defaults.set(captureSystemClipboard, forKey: Keys.captureSystem)
      lastObservedChangeCount = board.changeCount
    }
  }
  @Published var captureVoiceOutputs: Bool {
    didSet { defaults.set(captureVoiceOutputs, forKey: Keys.captureVoice) }
  }
  @Published var ignoredBundleIDs: [String] {
    didSet {
      defaults.set(ignoredBundleIDs, forKey: Keys.ignoredApps)
      lastObservedChangeCount = board.changeCount
    }
  }
  @Published var isPaused: Bool {
    didSet {
      defaults.set(isPaused, forKey: Keys.paused)
      lastObservedChangeCount = board.changeCount
    }
  }

  @Published private(set) var historyLimit: Int

  var onNotice: ((String) -> Void)?

  private var pollTimer: Timer?
  private var ignoredChangeCounts: Set<Int> = []
  private var suppressDepth = 0
  private var lastObservedChangeCount: Int

  init(
    databaseURL: URL? = nil,
    board: NSPasteboard = .general,
    defaults: UserDefaults = .standard
  ) {
    let store = ClipboardStore(at: databaseURL, maxEntries: defaults.integer(forKey: Keys.historyLimit))
    self.store = store
    self.historyLimit = store.maxEntries
    self.board = board
    self.defaults = defaults
    self.captureSystemClipboard = defaults.bool(forKey: Keys.captureSystem)
    self.isPaused = defaults.bool(forKey: Keys.paused)
    self.captureVoiceOutputs =
      defaults.object(forKey: Keys.captureVoice) == nil
      ? true : defaults.bool(forKey: Keys.captureVoice)
    self.ignoredBundleIDs = defaults.stringArray(forKey: Keys.ignoredApps) ?? []
    self.lastObservedChangeCount = board.changeCount
    self.iconCache.countLimit = 64

    self.storeSink = self.store.objectWillChange.sink { [weak self] _ in
      self?.objectWillChange.send()
    }
  }

  deinit {
    pollTimer?.invalidate()
  }

  func setHistoryLimit(_ limit: Int) {
    guard ClipboardStore.historyLimitOptions.contains(limit), limit != historyLimit else { return }
    do {
      try store.setHistoryLimit(limit)
      defaults.set(limit, forKey: Keys.historyLimit)
      historyLimit = limit
    } catch {
      store.storageError = error.localizedDescription
    }
  }

  // MARK: - Monitoring & Suppression

  func startMonitoring() {
    guard pollTimer == nil else { return }
    lastObservedChangeCount = board.changeCount
    let timer = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { _ = self?.pollNow() }
    }
    timer.tolerance = 0.1
    RunLoop.main.add(timer, forMode: .common)
    pollTimer = timer
  }

  func stopMonitoring() {
    pollTimer?.invalidate()
    pollTimer = nil
  }

  func ignoreChangeCount(_ count: Int) {
    ignoredChangeCounts.insert(count)
    if ignoredChangeCounts.count > 64 {
      let minKeep = count - 32
      ignoredChangeCounts = ignoredChangeCounts.filter { $0 >= minKeep }
    }
  }

  func setSuppressed(_ suppressed: Bool, currentChangeCount: Int?) {
    if suppressed {
      suppressDepth += 1
    } else {
      suppressDepth = max(0, suppressDepth - 1)
      if suppressDepth == 0, let currentChangeCount {
        lastObservedChangeCount = currentChangeCount
        ignoredChangeCounts.insert(currentChangeCount)
      }
    }
  }

  @discardableResult
  func pollNow(
    frontmostOverride: (bundleID: String, name: String)? = nil
  ) -> ClipboardEntry? {
    guard captureSystemClipboard, !isPaused, suppressDepth == 0 else { return nil }
    let currentCount = board.changeCount
    guard currentCount != lastObservedChangeCount else { return nil }
    lastObservedChangeCount = currentCount

    if ignoredChangeCounts.remove(currentCount) != nil {
      return nil
    }

    let pasteboardItems = board.pasteboardItems ?? []
    let allTypes =
      pasteboardItems.isEmpty
      ? (board.types ?? []).map(\.rawValue)
      : pasteboardItems.flatMap { $0.types.map(\.rawValue) }
    guard !allTypes.isEmpty else { return nil }

    if IsSecureEventInputEnabled() || ClipboardPlatformDetector.shouldIgnorePasteboard(allTypes) {
      return nil
    }

    let frontmost = frontmostOverride == nil ? NSWorkspace.shared.frontmostApplication : nil
    let frontBundleID = frontmostOverride?.bundleID ?? frontmost?.bundleIdentifier ?? ""
    if !frontBundleID.isEmpty && shouldIgnoreSource(frontBundleID) { return nil }

    let source = Self.reportedSource(
      labels: pasteboardItems.isEmpty
        ? (allTypes.contains(Self.sourceType.rawValue) ? [board.string(forType: Self.sourceType)] : [])
        : pasteboardItems.filter { $0.types.contains(Self.sourceType) }
          .map { $0.string(forType: Self.sourceType) })
    if let source, shouldIgnoreSource(source) { return nil }
    // Frontmost is a privacy veto, never proof of which process wrote the clipboard.
    if !ignoredBundleIDs.isEmpty && source == nil { return nil }
    guard board.changeCount == currentCount else { return nil }

    var capturedItems: [[CapturedRepresentation]] = []
    var totalEntryBytes = 0

    if !pasteboardItems.isEmpty {
      for (itemIdx, pbItem) in pasteboardItems.enumerated() {
        let itemTypeStrings = pbItem.types.map(\.rawValue)
        let hasCompactImage =
          itemTypeStrings.contains("public.png") || itemTypeStrings.contains("public.jpeg")

        var reps: [CapturedRepresentation] = []
        var typeOrder = 0
        for type in pbItem.types {
          let uti = type.rawValue
          if type == Self.sourceType || ClipboardPlatformDetector.skippedRepresentationTypes.contains(uti) { continue }
          guard let data = pbItem.data(forType: type), !data.isEmpty else { continue }
          if hasCompactImage && uti == "public.tiff" && data.count > Self.redundantTiffThreshold {
            continue
          }
          if data.count > Self.maxRepresentationBytes { continue }
          if totalEntryBytes + data.count > Self.maxEntryBytes { continue }
          reps.append(
            CapturedRepresentation(
              itemIndex: itemIdx, typeOrder: typeOrder, uti: uti, data: data))
          totalEntryBytes += data.count
          typeOrder += 1
        }
        if !reps.isEmpty { capturedItems.append(reps) }
      }
    } else if let types = board.types {
      var reps: [CapturedRepresentation] = []
      var typeOrder = 0
      for type in types {
        let uti = type.rawValue
        if type == Self.sourceType || ClipboardPlatformDetector.skippedRepresentationTypes.contains(uti) { continue }
        guard let data = board.data(forType: type), !data.isEmpty else { continue }
        if data.count > Self.maxRepresentationBytes { continue }
        if totalEntryBytes + data.count > Self.maxEntryBytes { continue }
        reps.append(CapturedRepresentation(itemIndex: 0, typeOrder: typeOrder, uti: uti, data: data))
        totalEntryBytes += data.count
        typeOrder += 1
      }
      if !reps.isEmpty { capturedItems.append(reps) }
    }

    guard !capturedItems.isEmpty, board.changeCount == currentCount else { return nil }

    let flat = capturedItems.flatMap { $0 }
    let analysis = ClipboardPlatformDetector.analyze(
      items: capturedItems,
      frontmostBundleID: source ?? "",
      frontmostAppName: source == frontBundleID ? frontmostOverride?.name ?? frontmost?.localizedName ?? "" : "")
    let thumbnailData = makeThumbnailPNG(from: flat)

    return store.saveSystemCopy(
      items: capturedItems,
      analysis: analysis,
      windowTitle: nil,
      thumbnailData: thumbnailData)
  }

  // MARK: - Voice Recording Capture

  @discardableResult
  func recordVoice(
    text: String,
    mode: VoiceMode,
    skill: String?,
    targetAppBundleID: String,
    targetAppName: String,
    recognitionID: Int64?
  ) -> ClipboardEntry? {
    guard captureVoiceOutputs, !isPaused, !IsSecureEventInputEnabled(),
      !shouldIgnoreSource(targetAppBundleID) else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    return store.saveVoiceEntry(
      text: text,
      mode: mode,
      skill: skill,
      targetAppBundleID: targetAppBundleID,
      targetAppName: targetAppName,
      recognitionID: recognitionID)
  }

  func updateVoiceEntry(recognitionID: Int64, text: String) {
    guard captureVoiceOutputs, !isPaused else { return }
    store.updateVoiceEntry(recognitionID: recognitionID, correctedText: text)
  }

  // MARK: - Copy Back & Paste Back

  @discardableResult
  func copyEntry(
    _ entry: ClipboardEntry,
    asPlainText: Bool = false,
    showNotice: Bool = true
  ) -> Bool {
    let success: Bool
    if asPlainText {
      board.clearContents()
      success = board.setString(entry.plainText, forType: .string)
    } else {
      let payload = store.loadPayload(for: entry.id)
      if payload.isEmpty {
        if !entry.plainText.isEmpty {
          board.clearContents()
          success = board.setString(entry.plainText, forType: .string)
        } else {
          success = false
        }
      } else {
        let items: [NSPasteboardItem] = payload.compactMap { group in
          let item = NSPasteboardItem()
          var wroteAny = false
          for (uti, data) in group.representations {
            if item.setData(data, forType: NSPasteboard.PasteboardType(uti)) {
              wroteAny = true
            }
          }
          return wroteAny ? item : nil
        }
        board.clearContents()
        if !items.isEmpty && board.writeObjects(items) {
          success = true
        } else if !entry.plainText.isEmpty {
          board.clearContents()
          success = board.setString(entry.plainText, forType: .string)
        } else {
          success = false
        }
      }
    }

    if success {
      let newCount = board.changeCount
      ignoreChangeCount(newCount)
      lastObservedChangeCount = newCount
      store.touch(entry.id)
      if showNotice {
        let message: String
        if asPlainText {
          message = "已复制纯文本"
        } else if entry.hasRichFormat {
          message = "已复制（保留\(entry.platformName)格式）"
        } else {
          message = "已复制到剪贴板"
        }
        onNotice?(message)
      }
    } else if showNotice {
      onNotice?("未能复制到剪贴板")
    }
    return success
  }

  func pasteEntry(
    _ entry: ClipboardEntry,
    asPlainText: Bool = false,
    to targetApp: NSRunningApplication?
  ) async {
    guard copyEntry(entry, asPlainText: asPlainText, showNotice: false) else {
      onNotice?("未能复制到剪贴板")
      return
    }

    let copiedChangeCount = board.changeCount
    if let targetApp, !targetApp.isTerminated,
      targetApp.processIdentifier != ProcessInfo.processInfo.processIdentifier
    {
      NSApp.yieldActivation(to: targetApp)
      targetApp.activate()
      let deadline = ContinuousClock.now + .milliseconds(250)
      while NSWorkspace.shared.frontmostApplication?.processIdentifier != targetApp.processIdentifier
        && ContinuousClock.now < deadline
      {
        try? await Task.sleep(for: .milliseconds(15))
      }
      try? await Task.sleep(for: .milliseconds(35))

      guard board.changeCount == copiedChangeCount else {
        onNotice?("剪贴板已更新，未自动粘贴")
        return
      }
      if NSWorkspace.shared.frontmostApplication?.processIdentifier == targetApp.processIdentifier,
        AXIsProcessTrusted(), CGPreflightPostEventAccess(), !IsSecureEventInputEnabled(),
        let key = Shortcut.commandKey(for: "v"),
        let source = CGEventSource(stateID: .privateState),
        let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
        let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
      {
        for event in [down, up] {
          event.flags = .maskCommand
          event.setIntegerValueField(.eventSourceUserData, value: editorShortcutEvent)
          event.postToPid(targetApp.processIdentifier)
        }
        return
      }
    }

    let message: String
    if asPlainText {
      message = "已复制纯文本，按 ⌘V 粘贴"
    } else if entry.hasRichFormat {
      message = "已复制（保留\(entry.platformName)格式），按 ⌘V 粘贴"
    } else {
      message = "已复制到剪贴板，按 ⌘V 粘贴"
    }
    onNotice?(message)
  }

  // MARK: - Queries & App Ignore List

  func filteredEntries(
    query: String,
    filter: ClipboardFilter,
    platformID: String?
  ) -> [ClipboardEntry] {
    switch filter {
    case .all:
      return store.search(query: query, platformID: platformID)
    case .voice:
      return store.search(query: query, origin: .voice, platformID: platformID)
    case .formatted:
      return store.search(query: query, onlyRichFormat: true, platformID: platformID)
    case .images:
      return store.search(query: query, contentKinds: [.image], platformID: platformID)
    case .files:
      return store.search(query: query, contentKinds: [.file], platformID: platformID)
    case .pinned:
      return store.search(query: query, onlyPinned: true, platformID: platformID)
    }
  }

  func addIgnoredApp(bundleID: String) {
    let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !ignoredBundleIDs.contains(trimmed) else { return }
    ignoredBundleIDs.append(trimmed)
  }

  func removeIgnoredApp(bundleID: String) {
    ignoredBundleIDs.removeAll { $0 == bundleID }
  }

  // MARK: - Icons & Thumbnails

  func icon(for entry: ClipboardEntry) -> NSImage? {
    if entry.isVoice || entry.sourceBundleID == "local.yuji.voice" {
      return NSApp.applicationIconImage
    }
    if !entry.sourceBundleID.isEmpty, let icon = appIcon(bundleID: entry.sourceBundleID) {
      return icon
    }
    return nil
  }

  func appIcon(bundleID: String) -> NSImage? {
    guard !bundleID.isEmpty else { return nil }
    if let cached = iconCache.object(forKey: bundleID as NSString) { return cached }
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
      return nil
    }
    let image = NSWorkspace.shared.icon(forFile: url.path)
    iconCache.setObject(image, forKey: bundleID as NSString)
    return image
  }

  private static func reportedSource(labels: [String?]) -> String? {
    guard !labels.isEmpty else { return nil }
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
    let normalized = labels.compactMap { raw -> String? in
      guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
        value.count <= 255, value.contains("."),
        value.unicodeScalars.allSatisfy({ allowed.contains($0) })
      else { return nil }
      return value
    }
    guard normalized.count == labels.count, let first = normalized.first,
      normalized.allSatisfy({ $0.caseInsensitiveCompare(first) == .orderedSame })
    else { return nil }
    return first
  }

  private func shouldIgnoreSource(_ bundleID: String) -> Bool {
    let id = bundleID.lowercased()
    return ignoredBundleIDs.contains { $0.lowercased() == id }
      || ["com.agilebits.", "com.1password.", "com.bitwarden.", "com.dashlane.",
          "com.apple.passwords", "org.keepassxc.", "com.lastpass.", "com.keepersecurity."]
        .contains { id.hasPrefix($0) }
  }

  private func makeThumbnailPNG(from reps: [CapturedRepresentation]) -> Data? {
    let imageTypes = ["public.png", "public.jpeg", "public.tiff", "com.compuserve.gif", "public.heic"]
    for uti in imageTypes {
      guard let data = reps.first(where: { $0.uti == uti })?.data,
        let source = CGImageSourceCreateWithData(data as CFData, nil)
      else { continue }
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: 320,
      ]
      guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
        continue
      }
      let destData = NSMutableData()
      guard let dest = CGImageDestinationCreateWithData(destData, "public.png" as CFString, 1, nil) else {
        continue
      }
      CGImageDestinationAddImage(dest, cgImage, nil)
      if CGImageDestinationFinalize(dest) {
        return destData as Data
      }
    }
    return nil
  }
}
