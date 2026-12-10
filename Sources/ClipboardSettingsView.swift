import SwiftUI

struct ClipboardSettingsView: View {
  @ObservedObject var manager: ClipboardManager

  @State private var query = ""
  @State private var filter: ClipboardFilter = .all
  @State private var platformFilter: String? = nil
  @State private var selectedID: Int64?

  private var filtered: [ClipboardEntry] {
    manager.filteredEntries(query: query, filter: filter, platformID: platformFilter)
  }

  private var selectedEntry: ClipboardEntry? {
    if let selectedID, let found = filtered.first(where: { $0.id == selectedID }) {
      return found
    }
    return filtered.first
  }

  var body: some View {
    VStack(spacing: 0) {
      VStack(spacing: 8) {
        HStack(spacing: 8) {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("搜索剪贴板、来源平台或语记语音记录…", text: $query)
            .textFieldStyle(.roundedBorder)
          if !query.isEmpty {
            Button("清除") { query = "" }
          }
        }
        ClipboardFilterBar(
          manager: manager,
          filter: $filter,
          platformFilter: $platformFilter
        )
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 8)
      Divider()

      HSplitView {
        ScrollView {
          if filtered.isEmpty {
            Text(query.isEmpty ? "还没有剪贴板记录" : "没有匹配的剪贴板记录")
              .foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, minHeight: 220)
          } else {
            LazyVStack(spacing: 4) {
              ForEach(filtered) { entry in
                ClipboardEntryRow(
                  manager: manager,
                  entry: entry,
                  selected: selectedEntry?.id == entry.id
                )
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                  selectedID = entry.id
                  _ = manager.copyEntry(entry, asPlainText: false)
                }
                .onTapGesture {
                  selectedID = entry.id
                }
              }
            }
            .padding(8)
          }
        }
        .frame(minWidth: 230, idealWidth: 265)

        if let entry = selectedEntry {
          ClipboardEntryDetailView(
            manager: manager,
            entry: entry,
            showPasteButtons: false,
            onPaste: { _ in },
            onCopy: { asPlain in _ = manager.copyEntry(entry, asPlainText: asPlain) }
          )
          .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
        } else {
          Text("选择一条剪贴板记录查看详情")
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
    }
    .overlay(alignment: .top) {
      if let error = manager.store.storageError {
        Text(error).font(.caption).foregroundStyle(.red).padding(4)
      }
    }
    .onChange(of: filtered.map(\.id)) { _, ids in
      if let current = selectedID, ids.contains(current) { return }
      selectedID = ids.first
    }
    .onAppear {
      if selectedID == nil { selectedID = filtered.first?.id }
    }
  }
}

struct ClipboardCaptureSettingsView: View {
  @ObservedObject var manager: ClipboardManager
  @ObservedObject var keys: Hotkeys
  let onViewHistory: () -> Void
  let onEditShortcut: () -> Void

  @State private var confirmingClear = false
  @State private var pendingHistoryLimit: Int?
  @State private var confirmingHistoryLimit = false
  @State private var confirmingIgnoreReset = false

  var body: some View {
    GroupBox("剪贴板") {
      VStack(alignment: .leading, spacing: 10) {
        Toggle("自动收录系统剪贴板", isOn: $manager.captureSystemClipboard)
        Toggle("收录语记成稿", isOn: $manager.captureVoiceOutputs)
        Toggle("暂停收录", isOn: $manager.isPaused)
          .help("恢复后不会补录暂停期间的内容")

        if !manager.ignoredBundleIDs.isEmpty {
          DisclosureGroup("旧版排除应用（\(manager.ignoredBundleIDs.count)）") {
            VStack(alignment: .leading, spacing: 8) {
              Text("保留排除名单时，无法确认来源的复制不会收录。")
                .foregroundStyle(.secondary)
              Text(manager.ignoredBundleIDs.joined(separator: "\n"))
                .font(.caption.monospaced())
                .textSelection(.enabled)
              Button("重置旧版名单…", role: .destructive) { confirmingIgnoreReset = true }
            }
            .padding(.top, 6)
          }
        }

        Divider()
        HStack {
          Text("保留条数")
          Spacer()
          Picker("保留条数", selection: Binding(
            get: { manager.historyLimit }, set: requestHistoryLimit
          )) {
            ForEach(ClipboardStore.historyLimitOptions, id: \.self) { limit in
              Text("\(limit) 条").tag(limit)
            }
          }
          .labelsHidden()
          .fixedSize()
          .help("历史仅保存在本机，置顶记录也计入保留条数")
        }

        HStack {
          Text("快速粘贴快捷键")
          Spacer()
          Text(keys.bindings.clipboard?.title ?? "未设置").monospaced()
          Button("更改…", action: onEditShortcut)
            .accessibilityLabel("更改快速粘贴快捷键")
        }

        Divider()
        HStack(spacing: 10) {
          let sizeText = ByteCountFormatter.string(
            fromByteCount: manager.store.totalStorageBytes(), countStyle: .file)
          Text("共 \(manager.store.entries.count) 条 · \(sizeText)")
            .font(.caption)
            .foregroundStyle(.secondary)
          Spacer()
          Button("查看历史", action: onViewHistory)
          Button("清空历史…", role: .destructive) { confirmingClear = true }
            .disabled(manager.store.entries.isEmpty)
        }

        if let error = manager.store.storageError {
          Text(error).font(.caption).foregroundStyle(.red)
        }
      }
      .font(.callout)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(4)
    }
    .alert("清空剪贴板历史？", isPresented: $confirmingClear) {
      Button("清空", role: .destructive) { manager.store.clearAll() }
      Button("取消", role: .cancel) {}
    } message: {
      Text("将删除此版本的剪贴板历史（包括置顶），不会清除系统当前剪贴板或语记识别历史。")
    }
    .alert("重置旧版排除名单？", isPresented: $confirmingIgnoreReset) {
      Button("重置名单", role: .destructive) { manager.resetLegacyIgnoredApps() }
      Button("取消", role: .cancel) {}
    } message: {
      Text("原先手动排除的应用可能重新被收录。密码管理器和标记为敏感的内容仍受保护，不会补录之前跳过的内容。")
    }
    .alert("减少剪贴板保留条数？", isPresented: $confirmingHistoryLimit, presenting: pendingHistoryLimit) { limit in
      Button("删除较旧记录", role: .destructive) {
        manager.setHistoryLimit(limit)
        pendingHistoryLimit = nil
      }
      Button("取消", role: .cancel) { pendingHistoryLimit = nil }
    } message: { limit in
      Text("只保留最近 \(limit) 条。较旧记录（可能包括置顶）会永久删除。")
    }
  }

  private func requestHistoryLimit(_ limit: Int) {
    if limit < manager.store.entries.count {
      pendingHistoryLimit = limit
      confirmingHistoryLimit = true
    } else {
      manager.setHistoryLimit(limit)
    }
  }
}
