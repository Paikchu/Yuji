import AppKit
import Carbon.HIToolbox
import SwiftUI

private enum ClipboardInk {
  static let paperTop = adaptive(0xf6f3eb, 0x1d2320)
  static let paperBottom = adaptive(0xebe5d7, 0x141816)
  static let surface = adaptive(0xfefcf7, 0x242b27)
  static let selectedRow = adaptive(0xe5efe9, 0x263d34)
  static let border = adaptive(0x161e1a, 0xf0eee5).opacity(0.12)
  static let ink = adaptive(0x161e1a, 0xf0eee5)
  static let inkSoft = adaptive(0x525d56, 0xbec7be)
  static let jade = adaptive(0x2d6a54, 0x77c9a6)
  static let amber = adaptive(0x9a5b13, 0xe8ab5c)
  static let azure = adaptive(0x235a9c, 0x7ab4f5)

  private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
      let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
      return NSColor(
        srgbRed: CGFloat((rgb >> 16) & 0xff) / 255,
        green: CGFloat((rgb >> 8) & 0xff) / 255,
        blue: CGFloat(rgb & 0xff) / 255,
        alpha: 1)
    })
  }
}

private final class ClipboardFloatingPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
}

@MainActor final class ClipboardPanelState: ObservableObject {
  @Published var query = ""
  @Published var filter: ClipboardFilter = .all
  @Published var platformFilter: String? = nil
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
    state.filter = .all
    state.platformFilter = nil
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
    let size = NSSize(width: 780, height: 520)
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
    p.isMovableByWindowBackground = true
    p.isReleasedWhenClosed = false
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    p.delegate = self

    let root = ClipboardPanelView(
      manager: manager,
      state: state,
      onPaste: { [weak self] entry, asPlainText in
        self?.paste(entry, asPlainText: asPlainText)
      },
      onCopy: { [weak self] entry, asPlainText in
        self?.copy(entry, asPlainText: asPlainText)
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
    let size = panel.frame.size
    let x = round(frame.midX - size.width * 0.5)
    let y = round(frame.minY + (frame.height - size.height) * 0.58)
    panel.setFrameOrigin(NSPoint(x: x, y: y))
  }

  private func filteredEntries() -> [ClipboardEntry] {
    manager.filteredEntries(
      query: state.query, filter: state.filter, platformID: state.platformFilter)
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

    // Tab cycles category filters
    if keyCode == 48 && flags.subtracting(.shift).isEmpty {
      let all = ClipboardFilter.allCases
      if let idx = all.firstIndex(of: state.filter) {
        let step = flags.contains(.shift) ? -1 : 1
        let next = (idx + step + all.count) % all.count
        state.filter = all[next]
      }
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
      // Cmd+P -> Pin
      if keyCode == 35 {
        if let entry = selectedEntry(in: list) {
          manager.store.togglePin(entry.id)
        }
        return true
      }
      // Cmd+Backspace -> Delete
      if keyCode == 51 {
        if let entry = selectedEntry(in: list) {
          let currentIdx = list.firstIndex(where: { $0.id == entry.id })
          manager.store.delete(entry.id)
          let updated = filteredEntries()
          if let currentIdx, !updated.isEmpty {
            state.selectedID = updated[min(currentIdx, updated.count - 1)].id
          } else {
            state.selectedID = updated.first?.id
          }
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
  let onCopy: (ClipboardEntry, Bool) -> Void
  let onClose: () -> Void

  @FocusState private var searchFocused: Bool

  private var filtered: [ClipboardEntry] {
    manager.filteredEntries(
      query: state.query, filter: state.filter, platformID: state.platformFilter)
  }

  private var selectedEntry: ClipboardEntry? {
    if let id = state.selectedID, let found = filtered.first(where: { $0.id == id }) {
      return found
    }
    return filtered.first
  }

  var body: some View {
    VStack(spacing: 0) {
      topBar
      Divider().opacity(0.6)
      ClipboardFilterBar(
        manager: manager,
        filter: $state.filter,
        platformFilter: $state.platformFilter
      )
      .padding(.horizontal, 14)
      .padding(.vertical, 8)
      Divider().opacity(0.6)

      HStack(spacing: 0) {
        entryList
          .frame(width: 325)
        Divider().opacity(0.6)
        detailPane
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }

      Divider().opacity(0.6)
      footerBar
    }
    .frame(width: 780, height: 520)
    .background(
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .fill(
          LinearGradient(
            colors: [ClipboardInk.paperTop, ClipboardInk.paperBottom],
            startPoint: .top, endPoint: .bottom))
    )
    .overlay(
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .strokeBorder(ClipboardInk.border, lineWidth: 1)
    )
    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    .onChange(of: state.focusSearchToken) { _, _ in
      DispatchQueue.main.async { searchFocused = true }
    }
    .onChange(of: filtered.map(\.id)) { _, ids in
      if let current = state.selectedID, ids.contains(current) { return }
      state.selectedID = ids.first
    }
    .onAppear {
      DispatchQueue.main.async { searchFocused = true }
    }
  }

  private var topBar: some View {
    HStack(spacing: 10) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(ClipboardInk.inkSoft)
      TextField("搜索剪贴板、来源平台或语记语音记录…", text: $state.query)
        .textFieldStyle(.plain)
        .font(.system(size: 13.5))
        .focused($searchFocused)
      if !state.query.isEmpty {
        Button {
          state.query = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
            .foregroundStyle(ClipboardInk.inkSoft)
        }
        .buttonStyle(.plain)
      }
      if !manager.captureSystemClipboard {
        Button("开启系统记录") { manager.captureSystemClipboard = true }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .help("在本机收录开启后复制的内容，最多保留最近 10 条")
      }
      if manager.isPaused {
        Button("已暂停收录") { manager.isPaused = false }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .tint(.orange)
      } else {
        Button {
          manager.isPaused = true
        } label: {
          Image(systemName: "pause.circle")
            .foregroundStyle(ClipboardInk.inkSoft)
        }
        .buttonStyle(.plain)
        .help("暂停收录系统剪贴板和语记成稿")
      }
      Button(action: onClose) {
        Image(systemName: "xmark")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(ClipboardInk.inkSoft)
          .frame(width: 22, height: 22)
          .background(Circle().fill(ClipboardInk.ink.opacity(0.06)))
      }
      .buttonStyle(.plain)
      .help("关闭 (Esc)")
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 11)
  }

  private var entryList: some View {
    ScrollViewReader { proxy in
      ScrollView {
        if filtered.isEmpty {
          VStack(spacing: 8) {
            Image(systemName: "doc.on.clipboard")
              .font(.system(size: 24))
              .foregroundStyle(ClipboardInk.inkSoft.opacity(0.6))
            Text(state.query.isEmpty ? "暂无剪贴板记录" : "没有匹配的内容")
              .font(.callout)
              .foregroundStyle(ClipboardInk.inkSoft)
          }
          .frame(maxWidth: .infinity, minHeight: 340)
        } else {
          LazyVStack(spacing: 4) {
            ForEach(Array(filtered.enumerated()), id: \.element.id) { index, entry in
              ClipboardEntryRow(
                manager: manager,
                entry: entry,
                selected: selectedEntry?.id == entry.id,
                quickNumber: index < 9 ? index + 1 : nil
              )
              .id(entry.id)
              .contentShape(Rectangle())
              .onTapGesture(count: 2) {
                state.selectedID = entry.id
                onPaste(entry, false)
              }
              .onTapGesture {
                state.selectedID = entry.id
              }
            }
          }
          .padding(8)
        }
      }
      .onChange(of: state.selectedID) { _, id in
        if let id {
          withAnimation(.easeOut(duration: 0.12)) {
            proxy.scrollTo(id, anchor: .center)
          }
        }
      }
    }
  }

  @ViewBuilder private var detailPane: some View {
    if let entry = selectedEntry {
      ClipboardEntryDetailView(
        manager: manager,
        entry: entry,
        showPasteButtons: true,
        onPaste: { asPlain in onPaste(entry, asPlain) },
        onCopy: { asPlain in onCopy(entry, asPlain) }
      )
    } else {
      VStack(spacing: 8) {
        Text("选择一条记录查看平台格式与内容")
          .foregroundStyle(ClipboardInk.inkSoft)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private var footerBar: some View {
    HStack(spacing: 14) {
      hint("↵", "粘贴")
      hint("⌥↵", "纯文本")
      hint("⌘C", "复制")
      hint("⌘1–9", "直贴")
      hint("⌘P", "置顶")
      hint("⌘⌫", "删除")
      Spacer()
      Text("共 \(filtered.count) 条")
        .font(.caption)
        .foregroundStyle(ClipboardInk.inkSoft)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
  }

  private func hint(_ key: String, _ label: String) -> some View {
    HStack(spacing: 4) {
      Text(key)
        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
        .padding(.horizontal, 5)
        .padding(.vertical, 1.5)
        .background(
          RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(ClipboardInk.ink.opacity(0.08)))
      Text(label)
        .font(.system(size: 11))
        .foregroundStyle(ClipboardInk.inkSoft)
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
