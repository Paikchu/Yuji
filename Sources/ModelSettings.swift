import AppKit
import SwiftUI

@MainActor final class ModelSettings: ObservableObject {
  @Published private(set) var entries: [LibraryModel] = []
  @Published var choices: [ModelRole: String] = [:]
  @Published private var operationMessage = ""
  @Published private var catalogError: String?
  var message: String { catalogError ?? operationMessage }
  @Published private(set) var progress: Double?
  @Published private(set) var running = false
  private(set) var defaultModels: [LibraryModel] = []
  private let installer = ModelInstaller()
  private var job: Task<Void, Never>?

  func reload() {
    guard !running else { return }
    do {
      entries = try ModelLibrary.entries()
      defaultModels = try ModelLibrary.defaults()
      for role in ModelRole.allCases {
        let group = entries.filter { $0.role == role }
        let ids = [
          choices[role], ModelLibrary.selectedID(role), defaultModels.first { $0.role == role }?.id,
        ]
        choices[role] =
          ids.compactMap { $0 }.first { id in group.contains { $0.id == id } } ?? group.first?.id
      }
      catalogError = nil
    } catch {
      entries = []
      catalogError = "无法读取模型清单。\n" + error.localizedDescription
    }
  }

  func add(_ model: LibraryModel) {
    do {
      try model.validate()
      try ModelLibrary.add(model)
      operationMessage = ""
      reload()
      choices[model.role] = model.id
    } catch { operationMessage = error.localizedDescription }
  }

  func apply(_ owner: VoiceApp) {
    guard !running, !owner.busy, !owner.updates.relaunching else {
      operationMessage = "请先结束当前操作。"
      return
    }
    let pair = ModelRole.allCases.compactMap { role in
      entries.first { $0.role == role && $0.id == choices[role] }
    }
    guard pair.count == ModelRole.allCases.count else {
      operationMessage = "请分别选择语音和文字模型。"
      return
    }
    let recovery = NetworkRecovery()
    running = true
    operationMessage = "正在准备模型…"
    progress = nil
    job = Task {
      defer {
        recovery.close()
        running = false
        progress = nil
        job = nil
        owner.updates.resumeIfIdle()
      }
      do {
        await owner.speech.releaseModels()
        await owner.writer.releaseModels()
        for model in pair {
          try Task.checkCancellation()
          operationMessage = "正在准备 \(model.name)…"
          progress = nil
          while true {
            do {
              try await installer.install(model) { text, fraction in
                self.operationMessage = text
                self.progress = fraction
              }
              break
            } catch {
              try Task.checkCancellation()
              if let rateLimit = error as? DownloadRateLimit {
                recovery.noteRateLimit(rateLimit)
                operationMessage = "服务器暂时限流，稍后继续下载 \(model.name)…"
              } else if NetworkInterruption.matches(error) {
                recovery.noteFailure()
                operationMessage = "网络中断，等待连接恢复后继续下载 \(model.name)…"
              } else {
                throw error
              }
              progress = nil
              try await recovery.waitForConnection()
              operationMessage = "正在继续下载 \(model.name)…"
            }
          }
        }
        try Task.checkCancellation()
        try ModelLibrary.select(pair)
        operationMessage = "模型已启用，可以离线使用。"
        owner.modelsDidChange()
      } catch {
        operationMessage =
          Task.isCancelled
          ? "已取消。已完成的文件会复用，未完成的下载可从中断处继续。"
          : error.localizedDescription
      }
    }
  }
  func remove(_ model: LibraryModel, owner: VoiceApp) {
    guard !running, !owner.busy, !owner.updates.relaunching else {
      operationMessage = "请先结束当前操作。"
      return
    }
    running = true
    operationMessage = "正在移除 \(model.name)…"
    job = Task {
      defer {
        running = false
        progress = nil
        job = nil
        owner.updates.resumeIfIdle()
      }
      do {
        if model.role == .speech {
          await owner.speech.releaseModels()
        } else {
          await owner.writer.releaseModels()
        }
        try ModelLibrary.remove(model)
        if choices[model.role] == model.id { choices[model.role] = nil }
        running = false
        reload()
        operationMessage = "已移除「\(model.name)」。可随时重新下载。"
        owner.modelsDidChange()
      } catch { operationMessage = error.localizedDescription }
    }
  }
  func cancel() { job?.cancel() }
}

struct ModelSettingsView: View {
  @ObservedObject var settings: ModelSettings
  let owner: VoiceApp
  @State private var adding = false
  @State private var role = ModelRole.speech
  @State private var name = ""
  @State private var repo = ""
  @State private var revision = ""
  @State private var removing: LibraryModel?

  private var installedModels: [LibraryModel] {
    settings.entries.filter { ModelLibrary.installed($0.location) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("本地模型").font(.title2.bold())
      Text("首次使用请选择语音和文字模型。默认模型约需下载 3 GB，下载后可离线使用。")
        .foregroundStyle(.secondary)
      ForEach(ModelRole.allCases, id: \.self) { role in
        Picker(
          role.title,
          selection: Binding(
            get: { settings.choices[role] ?? "" }, set: { settings.choices[role] = $0 })
        ) {
          ForEach(settings.entries.filter { $0.role == role }) { model in
            Text(model.name + state(model)).tag(model.id)
          }
        }
      }
      .disabled(settings.running)
      HStack {
        Menu("添加模型") {
          Button("从 Hugging Face 添加") { adding = true }
          ForEach(ModelRole.allCases, id: \.self) { role in
            Button("导入\(role.title)文件夹") { pickFolder(role) }
          }
        }.fixedSize()
        Button("编辑本地清单") {
          NSWorkspace.shared.open(
            [ModelLibrary.catalog],
            withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
            configuration: .init())
        }
        Button("重新读取") { settings.reload() }
      }.disabled(settings.running)
      if !installedModels.isEmpty {
        Divider()
        Text("已下载模型").font(.headline)
        ScrollView {
          VStack(alignment: .leading, spacing: 6) {
            ForEach(installedModels) { model in
              HStack(spacing: 8) {
                Text(model.name)
                Text(sizeText(model)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("移除") { removing = model }.disabled(settings.running)
              }
            }
          }.padding(.trailing, 2)
        }.frame(maxHeight: 132)
      }
      Text("语音支持 MLX Qwen3-ASR，文字支持 MLX Qwen3 指令模型。").font(.caption).foregroundStyle(.secondary)
      Divider()
      if !settings.message.isEmpty { Text(settings.message).textSelection(.enabled).font(.callout) }
      if settings.running {
        HStack(spacing: 8) {
          if let value = settings.progress {
            ProgressView(value: value)
            Text("\(Int((value * 100).rounded()))%")
              .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          } else {
            ProgressView().controlSize(.small)
          }
        }
      }
      HStack {
        if settings.running { Button("取消") { settings.cancel() } }
        Spacer()
        Button("准备并启用所选模型") { settings.apply(owner) }.disabled(
          settings.running || settings.entries.isEmpty)
      }
    }.padding(22).frame(minWidth: 470)
      .sheet(isPresented: $adding) {
        VStack(alignment: .leading, spacing: 12) {
          Text("添加 Hugging Face 模型").font(.headline)
          Picker("用途", selection: $role) {
            ForEach(ModelRole.allCases, id: \.self) { Text($0.title).tag($0) }
          }
          TextField("名称", text: $name)
          TextField("公开仓库，例如 mlx-community/模型名", text: $repo)
          TextField("仓库提交编号（40 位）", text: $revision)
          HStack {
            Button("取消") { adding = false }
            Spacer()
            Button("添加") {
              settings.add(
                LibraryModel(name: name, role: role, repository: repo, revision: revision))
              adding = false
            }.disabled(name.isEmpty || repo.isEmpty || revision.isEmpty)
          }
        }.padding(20).frame(width: 410)
      }
      .alert(
        "移除模型？",
        isPresented: Binding(
          get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing
      ) { model in
        Button("移除", role: .destructive) { settings.remove(model, owner: owner) }
        Button("取消", role: .cancel) {}
      } message: { model in
        Text("将删除「\(model.name)」已下载的模型文件，之后可随时重新下载。")
      }
  }

  private func sizeText(_ model: LibraryModel) -> String {
    guard let files = FileManager.default.enumerator(
      at: model.location, includingPropertiesForKeys: [.fileSizeKey])
    else { return "" }
    var total: Int64 = 0
    for case let url as URL in files {
      total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
    return total > 0 ? ByteCountFormatter.string(fromByteCount: total, countStyle: .file) : ""
  }

  private func state(_ model: LibraryModel) -> String {
    if ModelLibrary.selectedID(model.role) == model.id && ModelLibrary.installed(model.location) {
      return " · 使用中"
    }
    if ModelLibrary.installed(model.location) { return " · 已下载" }
    return ""
  }
  private func pickFolder(_ role: ModelRole) {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    if panel.runModal() == .OK, let url = panel.url {
      settings.add(LibraryModel(name: url.lastPathComponent, role: role, folder: url.path))
    }
  }
}
