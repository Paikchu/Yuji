import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ClipboardSettingsView: View {
  @ObservedObject var manager: ClipboardManager
  @ObservedObject var keys: Hotkeys
  let onOpenPanel: () -> Void
  let onEditShortcut: () -> Void

  @State private var query = ""
  @State private var filter: ClipboardFilter = .all
  @State private var platformFilter: String? = nil
  @State private var selectedID: Int64?
  @State private var confirmingClear = false
  @State private var pendingHistoryLimit: Int?
  @State private var confirmingHistoryLimit = false
  @State private var showMoreSettings = false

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
      settingsHeader
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
      Divider()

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
    .alert("清空剪贴板历史？", isPresented: $confirmingClear) {
      Button("清空", role: .destructive) {
        manager.store.clearAll()
        selectedID = filtered.first?.id
      }
      Button("取消", role: .cancel) {}
    } message: {
      Text("将删除语记保存的所有剪贴板历史（包括置顶），不会清除系统当前剪贴板或语记识别历史。")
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

  private var settingsHeader: some View {
    GroupBox {
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 14) {
          Toggle("自动收录系统剪贴板", isOn: $manager.captureSystemClipboard)
          Toggle("收录语记语音成稿", isOn: $manager.captureVoiceOutputs)
          Spacer()
          Picker("保留条数", selection: Binding(
            get: { manager.historyLimit }, set: requestHistoryLimit
          )) {
            ForEach(ClipboardStore.historyLimitOptions, id: \.self) { limit in
              Text("\(limit) 条").tag(limit)
            }
          }
          .fixedSize()
          .controlSize(.small)
          .help("历史仅保存在本机，置顶记录也计入保留条数")
        }

        HStack(spacing: 10) {
          Text("呼出快捷键：")
            .font(.callout)
            .foregroundStyle(.secondary)
          Text(keys.bindings.clipboard?.title ?? "未设置")
            .font(.callout.monospaced())
          Button("更改快捷键", action: onEditShortcut)
            .controlSize(.small)
          Button("呼出快捷剪贴板", action: onOpenPanel)
            .controlSize(.small)
          Spacer()
          let sizeText = ByteCountFormatter.string(
            fromByteCount: manager.store.totalStorageBytes(), countStyle: .file)
          Text("共 \(manager.store.entries.count) 条 · \(sizeText)")
            .font(.caption)
            .foregroundStyle(.secondary)
          Button("清空历史…", role: .destructive) { confirmingClear = true }
            .controlSize(.small)
            .disabled(manager.store.entries.isEmpty)
        }

        DisclosureGroup("隐私与忽略应用", isExpanded: $showMoreSettings) {
          VStack(alignment: .leading, spacing: 8) {
            Toggle("暂停收录", isOn: $manager.isPaused)
            Text("会跳过已标记的敏感内容和已识别的密码管理器。未标记内容不保证能识别，复制敏感信息前可暂停收录。")
              .font(.caption)
              .foregroundStyle(.secondary)

            HStack {
              Text("忽略应用")
                .font(.caption)
                .foregroundStyle(.secondary)
              Spacer()
              Button("添加应用…", action: pickIgnoredApp)
                .controlSize(.small)
            }

            if manager.ignoredBundleIDs.isEmpty {
              Text("尚未添加忽略应用")
                .font(.caption2)
                .foregroundStyle(.secondary)
            } else {
              Text("已启用来源保护：不收录来自忽略应用或未声明来源的系统复制。这可能跳过部分普通复制；只影响之后的记录。")
                .font(.caption)
                .foregroundStyle(.secondary)
              ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                  ForEach(manager.ignoredBundleIDs, id: \.self) { bundleID in
                    HStack(spacing: 4) {
                      Text(appDisplayName(for: bundleID))
                        .font(.caption)
                      Button {
                        manager.removeIgnoredApp(bundleID: bundleID)
                      } label: {
                        Image(systemName: "xmark.circle.fill")
                          .font(.caption2)
                      }
                      .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.secondary.opacity(0.14)))
                  }
                }
              }
            }
          }
          .padding(.top, 6)
        }
        .font(.callout)
      }
      .padding(4)
    }
  }

  private func pickIgnoredApp() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.applicationBundle]
    panel.allowsMultipleSelection = true
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    if panel.runModal() == .OK {
      for url in panel.urls {
        if let bundle = Bundle(url: url), let id = bundle.bundleIdentifier {
          manager.addIgnoredApp(bundleID: id)
        }
      }
    }
  }

  private func appDisplayName(for bundleID: String) -> String {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
      let bundle = Bundle(url: url)
    else { return bundleID }
    return (bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String)
      ?? (bundle.localizedInfoDictionary?["CFBundleName"] as? String)
      ?? (bundle.infoDictionary?["CFBundleDisplayName"] as? String)
      ?? (bundle.infoDictionary?["CFBundleName"] as? String)
      ?? bundleID
  }
}
