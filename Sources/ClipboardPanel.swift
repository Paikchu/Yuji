import AppKit
import Carbon.HIToolbox
import SwiftUI

private enum ClipboardInk {
  // Follow the same semantic colors and system accent as the rest of Yuji.
  static let surface = Color(nsColor: .controlBackgroundColor)
  static let selectedRow = Color.accentColor.opacity(0.14)
  static let border = Color(nsColor: .separatorColor)
  static let ink = Color.primary
  static let inkSoft = Color.secondary
  static let jade = Color.accentColor
  static let amber = Color.secondary
  static let azure = Color.accentColor
}

private final class ClipboardFloatingPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
}

@MainActor final class ClipboardPanelState: ObservableObject {
  @Published var query = ""
  @Published var selectedID: Int64?
  @Published var focusSearchToken = 0
}

@MainActor final class ClipboardPanelController: NSObject, NSWindowDelegate {
  let manager: ClipboardManager
  private let state = ClipboardPanelState()
  private var panel: ClipboardFloatingPanel?
  private var previousApp: NSRunningApplication?
  private var keyMonitor: Any?

  var isVisible: Bool { panel?.isVisible == true }

  init(manager: ClipboardManager) {
    self.manager = manager
    super.init()
  }

  func toggle() {
    if isVisible {
      close(restoreFocus: true)
    } else {
      open()
    }
  }

  func open() {
    let front = NSWorkspace.shared.frontmostApplication
    previousApp = front.flatMap {
      $0.processIdentifier != ProcessInfo.processInfo.processIdentifier ? $0 : nil
    }

    state.query = ""
    state.selectedID = manager.store.entries.first?.id
    state.focusSearchToken += 1

    let panel = ensurePanel()
    position(panel)
    installKeyMonitor()
    NSApp.activate(ignoringOtherApps: true)
    panel.makeKeyAndOrderFront(nil)
  }

  func close(restoreFocus: Bool) {
    let target = previousApp
    previousApp = nil
    removeKeyMonitor()
    panel?.orderOut(nil)
    if restoreFocus, let app = target, !app.isTerminated {
      NSApp.yieldActivation(to: app)
      app.activate()
    }
  }

  func windowDidResignKey(_ notification: Notification) {
    if notification.object as? NSWindow === panel {
      close(restoreFocus: false)
    }
  }

  private func ensurePanel() -> ClipboardFloatingPanel {
    if let panel { return panel }
    let size = NSSize(width: 380, height: 470)
    let p = ClipboardFloatingPanel(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.borderless, .fullSizeContentView],
      backing: .buffered,
      defer: false)
    p.level = .floating
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = true
    p.hidesOnDeactivate = false
    p.isFloatingPanel = true
    p.isMovableByWindowBackground = false
    p.isReleasedWhenClosed = false
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    p.delegate = self

    let root = ClipboardPanelView(
      manager: manager,
      state: state,
      onPaste: { [weak self] entry, asPlainText in
        self?.paste(entry, asPlainText: asPlainText)
      },
      onClose: { [weak self] in
        self?.close(restoreFocus: true)
      })
    let host = NSHostingView(rootView: root)
    host.sizingOptions = []
    p.contentView = host
    panel = p
    return p
  }

  private func position(_ panel: NSPanel) {
    let screen =
      NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
      ?? NSScreen.main
    let frame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
    let margin: CGFloat = 16
    let width = min(380, max(1, frame.width - margin * 2))
    let height = min(470, max(1, frame.height - margin * 2))
    panel.setFrame(
      NSRect(x: frame.maxX - width - margin, y: round(frame.midY - height / 2),
             width: width, height: height),
      display: false)
  }

  private func filteredEntries() -> [ClipboardEntry] {
    manager.filteredEntries(query: state.query, filter: .all, platformID: nil)
  }

  private func selectedEntry(in list: [ClipboardEntry]) -> ClipboardEntry? {
    if let id = state.selectedID, let found = list.first(where: { $0.id == id }) {
      return found
    }
    return list.first
  }

  private func paste(_ entry: ClipboardEntry, asPlainText: Bool) {
    let target = previousApp
    previousApp = nil
    removeKeyMonitor()
    panel?.orderOut(nil)
    Task { @MainActor in
      await manager.pasteEntry(entry, asPlainText: asPlainText, to: target)
    }
  }

  private func copy(_ entry: ClipboardEntry, asPlainText: Bool) {
    _ = manager.copyEntry(entry, asPlainText: asPlainText, showNotice: true)
    close(restoreFocus: true)
  }

  private func moveSelection(delta: Int) {
    let list = filteredEntries()
    guard !list.isEmpty else {
      state.selectedID = nil
      return
    }
    if let current = state.selectedID, let idx = list.firstIndex(where: { $0.id == current }) {
      let next = max(0, min(list.count - 1, idx + delta))
      state.selectedID = list[next].id
    } else {
      state.selectedID = list.first?.id
    }
  }

  private func installKeyMonitor() {
    removeKeyMonitor()
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, self.isVisible else { return event }
      return self.handleKeyDown(event) ? nil : event
    }
  }

  private func removeKeyMonitor() {
    if let keyMonitor {
      NSEvent.removeMonitor(keyMonitor)
      self.keyMonitor = nil
    }
  }

  private func handleKeyDown(_ event: NSEvent) -> Bool {
    // Let the input method commit or cancel its candidate before acting on a history item.
    if let editor = panel?.firstResponder as? NSTextView, editor.hasMarkedText() {
      return false
    }
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    let keyCode = event.keyCode
    let list = filteredEntries()

    // Esc
    if keyCode == 53 {
      if !state.query.isEmpty {
        state.query = ""
      } else {
        close(restoreFocus: true)
      }
      return true
    }

    // Up / Down or Ctrl+P / Ctrl+N
    if keyCode == 125 || (keyCode == 45 && flags == .control) {
      moveSelection(delta: 1)
      return true
    }
    if keyCode == 126 || (keyCode == 35 && flags == .control) {
      moveSelection(delta: -1)
      return true
    }

    // Enter / Return
    if keyCode == 36 || keyCode == 76 {
      guard let entry = selectedEntry(in: list) else { return true }
      if flags.contains(.shift) {
        copy(entry, asPlainText: false)
      } else {
        paste(entry, asPlainText: flags.contains(.option))
      }
      return true
    }

    // Cmd shortcuts
    if flags.contains(.command) && !flags.contains(.control) {
      // Cmd+1..9
      let numberKeys: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
      if !flags.contains(.option), let idx = numberKeys.firstIndex(of: keyCode), idx < list.count {
        paste(list[idx], asPlainText: false)
        return true
      }
      // Cmd+C
      if keyCode == 8 {
        if let tv = panel?.firstResponder as? NSTextView, tv.selectedRange().length > 0 {
          return false
        }
        if let entry = selectedEntry(in: list) {
          copy(entry, asPlainText: flags.contains(.option))
        }
        return true
      }

    }

    return false
  }
}

// MARK: - Quick Panel View

private struct ClipboardPanelView: View {
  @ObservedObject var manager: ClipboardManager
  @ObservedObject var state: ClipboardPanelState
  let onPaste: (ClipboardEntry, Bool) -> Void
  let onClose: () -> Void

  @FocusState private var searchFocused: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var entries: [ClipboardEntry] {
    manager.filteredEntries(query: state.query, filter: .all, platformID: nil)
  }

  private var selectedID: Int64? {
    if let id = state.selectedID, entries.contains(where: { $0.id == id }) { return id }
    return entries.first?.id
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
        TextField("搜索剪贴板", text: $state.query)
          .textFieldStyle(.plain)
          .font(.system(size: 14))
          .focused($searchFocused)
        if !state.query.isEmpty {
          Button { state.query = "" } label: {
            Image(systemName: "xmark.circle.fill")
          }
          .buttonStyle(.plain)
          .foregroundStyle(.secondary)
          .accessibilityLabel("清除搜索")
        }
        Button(action: onClose) {
          Image(systemName: "xmark")
            .frame(width: 26, height: 24)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityLabel("关闭")
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 10)

      Divider()
      if entries.isEmpty {
        Text(emptyMessage)
          .font(.callout)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .padding(18)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 3) {
              ForEach(entries) { entry in
                Button { onPaste(entry, false) } label: {
                  row(entry, selected: selectedID == entry.id)
                }
                .buttonStyle(.plain)
                .id(entry.id)
                .accessibilityAddTraits(selectedID == entry.id ? .isSelected : [])
              }
            }
            .padding(8)
          }
          .onChange(of: selectedID) { _, id in
            guard let id else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
              proxy.scrollTo(id)
            }
          }
        }
        Divider()
        HStack(spacing: 12) {
          Text("↑↓ 选择")
          Text("↵ 粘贴")
          Spacer()
          Text(state.query.isEmpty ? "Esc 关闭" : "Esc 清除搜索")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    .overlay {
      RoundedRectangle(cornerRadius: 14).strokeBorder(ClipboardInk.border, lineWidth: 1)
        .allowsHitTesting(false)
    }
    .clipShape(RoundedRectangle(cornerRadius: 14))
    .onChange(of: state.focusSearchToken) { _, _ in focusSearch() }
    .onChange(of: entries.map(\.id)) { _, ids in
      if let current = state.selectedID, ids.contains(current) { return }
      state.selectedID = ids.first
    }
    .onAppear { focusSearch() }
  }

  private var emptyMessage: String {
    if !state.query.isEmpty { return "没有匹配的内容" }
    if manager.isPaused { return "收录已暂停，可前往设置恢复。" }
    if !manager.captureSystemClipboard { return "还没有记录。可在设置中开启系统剪贴板收录。" }
    return "暂无剪贴板记录"
  }

  private func focusSearch() {
    DispatchQueue.main.async { searchFocused = true }
  }

  private func row(_ entry: ClipboardEntry, selected: Bool) -> some View {
    HStack(spacing: 10) {
      if entry.contentKind == .image,
        let image = manager.store.loadThumbnail(for: entry)
      {
        Image(nsImage: image)
          .resizable()
          .scaledToFit()
          .frame(width: 36, height: 36)
          .accessibilityHidden(true)
      } else {
        Image(systemName: rowIcon(entry))
          .font(.system(size: 14))
          .foregroundStyle(.secondary)
          .frame(width: 24)
          .accessibilityHidden(true)
      }

      Text(rowText(entry))
        .font(.system(size: 13))
        .foregroundStyle(.primary)
        .lineLimit(2)
        .frame(maxWidth: .infinity, alignment: .leading)

      if selected {
        Image(systemName: "return")
          .font(.caption)
          .foregroundStyle(Color.accentColor)
          .accessibilityHidden(true)
      }
    }
    .padding(.horizontal, 9)
    .padding(.vertical, 8)
    .frame(minHeight: 40)
    .background(
      selected ? Color.accentColor.opacity(0.14) : .clear,
      in: RoundedRectangle(cornerRadius: 8))
    .contentShape(Rectangle())
  }

  private func rowText(_ entry: ClipboardEntry) -> String {
    if entry.contentKind == .image || entry.contentKind == .file { return entry.previewTitle }
    let text = String(entry.plainText.prefix(480)).trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? entry.previewTitle : text
  }

  private func rowIcon(_ entry: ClipboardEntry) -> String {
    switch entry.contentKind {
    case .image: "photo"
    case .file: "doc"
    case .link: "link"
    default: entry.isVoice ? "waveform" : "text.alignleft"
    }
  }
}

// MARK: - Reusable Components (Shared with ClipboardSettingsView)

struct ClipboardFilterBar: View {
  @ObservedObject var manager: ClipboardManager
  @Binding var filter: ClipboardFilter
  @Binding var platformFilter: String?

  var body: some View {
    let platforms = manager.store.distinctPlatforms()
    HStack(spacing: 6) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 6) {
          ForEach(ClipboardFilter.allCases) { item in
            let active = filter == item
            Button {
              filter = item
            } label: {
              Text(item.rawValue)
                .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? Color.white : ClipboardInk.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                  Capsule(style: .continuous)
                    .fill(active ? ClipboardInk.jade : ClipboardInk.ink.opacity(0.06)))
            }
            .buttonStyle(.plain)
          }
        }
      }
      Spacer(minLength: 4)
      Menu {
        Button("所有平台") { platformFilter = nil }
        if !platforms.isEmpty { Divider() }
        ForEach(platforms, id: \.id) { item in
          Button("\(item.name) (\(item.count))") { platformFilter = item.id }
        }
      } label: {
        let currentName =
          platformFilter.flatMap { id in platforms.first(where: { $0.id == id })?.name }
          ?? "所有平台"
        HStack(spacing: 4) {
          Image(systemName: "app.badge")
          Text(currentName)
          Image(systemName: "chevron.down").font(.system(size: 9))
        }
        .font(.system(size: 11.5))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(ClipboardInk.ink.opacity(0.06)))
      }
      .menuStyle(.borderlessButton)
      .fixedSize()
    }
  }
}

struct ClipboardEntryRow: View {
  @ObservedObject var manager: ClipboardManager
  let entry: ClipboardEntry
  let selected: Bool
  var quickNumber: Int? = nil

  private var badgeColor: Color {
    if entry.isVoice { return ClipboardInk.jade }
    switch entry.contentKind {
    case .image, .file, .link: return ClipboardInk.azure
    case .richText, .html, .platformObject: return ClipboardInk.amber
    case .text: return ClipboardInk.inkSoft
    }
  }

  var body: some View {
    HStack(alignment: .top, spacing: 9) {
      leadingIcon
      VStack(alignment: .leading, spacing: 4) {
        Text(entry.previewTitle)
          .font(.system(size: 12.5, weight: .medium))
          .foregroundStyle(ClipboardInk.ink)
          .lineLimit(2)
          .frame(maxWidth: .infinity, alignment: .leading)

        HStack(spacing: 6) {
          Text(entry.platformName)
            .font(.system(size: 10.5))
            .foregroundStyle(ClipboardInk.inkSoft)
            .lineLimit(1)

          Text(entry.formatLabel)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(badgeColor)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
              Capsule(style: .continuous).fill(badgeColor.opacity(0.12)))
            .lineLimit(1)

          Spacer(minLength: 2)

          if entry.pinned {
            Image(systemName: "pin.fill")
              .font(.system(size: 9))
              .foregroundStyle(ClipboardInk.amber)
          }

          if let quickNumber {
            Text("⌘\(quickNumber)")
              .font(.system(size: 9.5, design: .monospaced))
              .foregroundStyle(ClipboardInk.inkSoft.opacity(0.85))
          } else {
            Text(Self.relativeTime(entry.updatedAt))
              .font(.system(size: 10))
              .foregroundStyle(ClipboardInk.inkSoft.opacity(0.8))
          }
        }
      }
    }
    .padding(.horizontal, 9)
    .padding(.vertical, 7)
    .background(
      RoundedRectangle(cornerRadius: 9, style: .continuous)
        .fill(selected ? ClipboardInk.selectedRow : Color.clear))
    .overlay(
      RoundedRectangle(cornerRadius: 9, style: .continuous)
        .strokeBorder(selected ? ClipboardInk.jade.opacity(0.35) : Color.clear, lineWidth: 1))
  }

  @ViewBuilder private var leadingIcon: some View {
    if let thumb = manager.store.loadThumbnail(for: entry) {
      Image(nsImage: thumb)
        .resizable()
        .scaledToFill()
        .frame(width: 30, height: 30)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    } else if let appIcon = manager.icon(for: entry) {
      Image(nsImage: appIcon)
        .resizable()
        .scaledToFit()
        .frame(width: 24, height: 24)
        .padding(3)
    } else {
      Image(systemName: entry.isVoice ? "waveform" : "doc.on.clipboard")
        .font(.system(size: 13))
        .foregroundStyle(ClipboardInk.jade)
        .frame(width: 30, height: 30)
        .background(
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(ClipboardInk.ink.opacity(0.06)))
    }
  }

  private static func relativeTime(_ date: Date) -> String {
    let diff = Int(Date().timeIntervalSince(date))
    if diff < 45 { return "刚刚" }
    if diff < 3600 { return "\(diff / 60)分钟前" }
    if diff < 86400 { return "\(diff / 3600)小时前" }
    return date.formatted(date: .numeric, time: .omitted)
  }
}

struct ClipboardEntryDetailView: View {
  @ObservedObject var manager: ClipboardManager
  let entry: ClipboardEntry
  let showPasteButtons: Bool
  let onPaste: (Bool) -> Void
  let onCopy: (Bool) -> Void

  @State private var showFormats = false

  var body: some View {
    let reps = manager.store.representationInfos(for: entry.id)
    VStack(alignment: .leading, spacing: 12) {
      header
      formatBanner(reps: reps)
      contentPreview
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      actionBar
    }
    .padding(14)
  }

  private var header: some View {
    HStack(alignment: .top, spacing: 10) {
      if let icon = manager.icon(for: entry) {
        Image(nsImage: icon)
          .resizable()
          .scaledToFit()
          .frame(width: 32, height: 32)
      } else {
        Image(systemName: entry.isVoice ? "waveform" : "doc.on.clipboard")
          .font(.system(size: 16))
          .foregroundStyle(ClipboardInk.jade)
          .frame(width: 32, height: 32)
          .background(RoundedRectangle(cornerRadius: 8).fill(ClipboardInk.ink.opacity(0.06)))
      }

      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 6) {
          Text(entry.platformName)
            .font(.headline)
          if let urlString = entry.sourceURL, let url = URL(string: urlString),
            ["http", "https"].contains(url.scheme?.lowercased() ?? "")
          {
            Link(destination: url) {
              Label(url.host ?? "来源网页", systemImage: "arrow.up.right.square")
                .font(.caption)
                .lineLimit(1)
            }
          }
        }
        Text(
          entry.sourceSummary + " · "
            + entry.updatedAt.formatted(date: .abbreviated, time: .shortened)
        )
        .font(.caption)
        .foregroundStyle(ClipboardInk.inkSoft)
        .lineLimit(1)
        if let title = entry.windowTitle, !title.isEmpty {
          Text(title)
            .font(.caption2)
            .foregroundStyle(ClipboardInk.inkSoft.opacity(0.85))
            .lineLimit(1)
        }
      }

      Spacer()

      Button {
        manager.store.togglePin(entry.id)
      } label: {
        Image(systemName: entry.pinned ? "pin.fill" : "pin")
          .foregroundStyle(entry.pinned ? ClipboardInk.amber : ClipboardInk.inkSoft)
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .help(entry.pinned ? "取消置顶" : "置顶此条")

      Button(role: .destructive) {
        manager.store.delete(entry.id)
      } label: {
        Image(systemName: "trash")
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .help("删除此条记录")
    }
  }

  private func formatBanner(reps: [ClipboardRepresentationInfo]) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Label(entry.formatLabel, systemImage: entry.hasRichFormat ? "sparkles.rectangle.stack" : "text.alignleft")
          .font(.caption.weight(.medium))
          .foregroundStyle(entry.hasRichFormat ? ClipboardInk.amber : ClipboardInk.jade)
        ForEach(entry.formatTags.prefix(3), id: \.self) { tag in
          if tag != entry.formatLabel {
            Text(tag)
              .font(.caption2)
              .padding(.horizontal, 6)
              .padding(.vertical, 2)
              .background(Capsule().fill(ClipboardInk.ink.opacity(0.06)))
          }
        }
        Spacer()
        Text("\(entry.itemCount) 项 · \(reps.count) 种格式 · \(entry.formattedSize)")
          .font(.caption2)
          .foregroundStyle(ClipboardInk.inkSoft)
      }

      if !reps.isEmpty {
        DisclosureGroup("原生格式详情 (\(reps.count) 种)", isExpanded: $showFormats) {
          VStack(alignment: .leading, spacing: 3) {
            ForEach(reps) { rep in
              HStack {
                Text(ClipboardPlatformDetector.humanReadableUTI(rep.uti))
                  .font(.caption2)
                  .lineLimit(1)
                Spacer()
                Text(rep.uti)
                  .font(.system(size: 10, design: .monospaced))
                  .foregroundStyle(ClipboardInk.inkSoft)
                  .lineLimit(1)
                Text(ByteCountFormatter.string(fromByteCount: Int64(rep.byteSize), countStyle: .file))
                  .font(.caption2.monospacedDigit())
                  .foregroundStyle(ClipboardInk.inkSoft)
              }
            }
          }
          .padding(.top, 4)
        }
        .font(.caption)
        .foregroundStyle(ClipboardInk.inkSoft)
      }
    }
    .padding(9)
    .background(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .fill(ClipboardInk.surface))
    .overlay(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .strokeBorder(ClipboardInk.border, lineWidth: 1))
  }

  @ViewBuilder private var contentPreview: some View {
    if entry.contentKind == .image, let image = manager.store.loadPreviewImage(for: entry.id) {
      ScrollView([.horizontal, .vertical]) {
        Image(nsImage: image)
          .resizable()
          .scaledToFit()
          .frame(maxWidth: 420, maxHeight: 280)
          .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
          .padding(8)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(ClipboardInk.surface))
      .overlay(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .strokeBorder(ClipboardInk.border, lineWidth: 1))
    } else if entry.contentKind == .file {
      let urls = manager.store.loadFileURLs(for: entry.id)
      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(urls, id: \.self) { url in
            HStack(spacing: 8) {
              Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 24, height: 24)
              VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent).font(.callout.weight(.medium))
                Text(url.path).font(.caption2).foregroundStyle(ClipboardInk.inkSoft).lineLimit(1)
              }
              Spacer()
              Button("在访达中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
              }
              .controlSize(.small)
            }
            Divider()
          }
        }
        .padding(10)
      }
      .background(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(ClipboardInk.surface))
      .overlay(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .strokeBorder(ClipboardInk.border, lineWidth: 1))
    } else if entry.contentKind == .richText, let attr = manager.store.loadRTFPreview(for: entry.id) {
      SafeAttributedPreview(attributedString: attr)
        .background(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(ClipboardInk.surface))
        .overlay(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(ClipboardInk.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    } else {
      ScrollView {
        Text(entry.plainText)
          .font(.system(size: 13))
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(12)
      }
      .background(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(ClipboardInk.surface))
      .overlay(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .strokeBorder(ClipboardInk.border, lineWidth: 1))
    }
  }

  @ViewBuilder private var actionButtons: some View {
    if showPasteButtons {
      Button("粘贴") { onPaste(false) }
        .buttonStyle(.borderedProminent)
        .tint(ClipboardInk.jade)
        .help(entry.hasRichFormat ? "保留格式粘贴（回车）" : "粘贴（回车）")
        .fixedSize()
    }
    Button("复制") { onCopy(false) }
      .buttonStyle(.bordered)
      .help(entry.hasRichFormat ? "复制并保留原始格式" : "复制到系统剪贴板")
      .fixedSize()
    if entry.hasRichFormat && !entry.plainText.isEmpty {
      if showPasteButtons {
        Button("纯文本粘贴") { onPaste(true) }
          .buttonStyle(.bordered)
          .help("仅粘贴纯文本（⌥回车）")
          .fixedSize()
      }
      Button("纯文本复制") { onCopy(true) }
        .buttonStyle(.bordered)
        .fixedSize()
    }
  }

  private var actionBar: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) { actionButtons }
      VStack(alignment: .leading, spacing: 6) { actionButtons }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct SafeAttributedPreview: NSViewRepresentable {
  let attributedString: NSAttributedString

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = false
    scroll.drawsBackground = false

    let tv = NSTextView()
    tv.isEditable = false
    tv.isSelectable = true
    tv.drawsBackground = false
    tv.textContainerInset = NSSize(width: 10, height: 10)
    tv.isVerticallyResizable = true
    tv.isHorizontallyResizable = false
    tv.autoresizingMask = [.width]
    tv.textContainer?.widthTracksTextView = true
    scroll.documentView = tv
    return scroll
  }

  func updateNSView(_ nsView: NSScrollView, context: Context) {
    guard let tv = nsView.documentView as? NSTextView else { return }
    tv.textStorage?.setAttributedString(attributedString)
  }
}
