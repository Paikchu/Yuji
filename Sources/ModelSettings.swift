import AppKit
import SwiftUI

@MainActor final class ModelSettings: ObservableObject {
  @Published private(set) var entries: [LibraryModel] = []
  @Published var choices: [ModelRole: String] = [:]
  @Published var message = ""
  @Published private(set) var running = false
  private let installer = ModelInstaller()
  private var job: Task<Void, Never>?

  func reload() {
    guard !running else { return }
    do {
      entries = try ModelLibrary.entries()
      let defaults = try ModelLibrary.defaults()
      for role in ModelRole.allCases {
        let group = entries.filter { $0.role == role }
        let ids = [
          choices[role], ModelLibrary.selectedID(role), defaults.first { $0.role == role }?.id,
        ]
        choices[role] =
          ids.compactMap { $0 }.first { id in group.contains { $0.id == id } } ?? group.first?.id
      }
      message = ""
    } catch {
      entries = []
      message = "无法读取模型清单。\n" + error.localizedDescription
    }
  }

  func add(_ model: LibraryModel) {
    do {
      try model.validate()
      try ModelLibrary.add(model)
      reload()
      choices[model.role] = model.id
    } catch { message = error.localizedDescription }
  }

  func apply(_ owner: VoiceApp) {
    guard !running, !owner.busy, !owner.updates.relaunching else {
      message = "请先结束当前操作。"
      return
    }
    let pair = ModelRole.allCases.compactMap { role in
      entries.first { $0.role == role && $0.id == choices[role] }
    }
    guard pair.count == ModelRole.allCases.count else {
      message = "请分别选择语音和文字模型。"
      return
    }
    running = true
    message = "正在准备模型…"
    job = Task {
      defer {
        running = false
        job = nil
        owner.updates.resumeIfIdle()
      }
      do {
        await owner.speech.releaseModels()
        await owner.writer.releaseModels()
        for model in pair {
          try Task.checkCancellation()
          try await installer.install(model) { self.message = $0 }
        }
        try Task.checkCancellation()
        try ModelLibrary.select(pair)
        message = "模型已启用，可以离线使用。"
        owner.modelsDidChange()
      } catch { message = Task.isCancelled ? "已取消。再次下载会复用已完成的文件。" : error.localizedDescription }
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
          Button("从 Hugging Face 添加…") { adding = true }
          ForEach(ModelRole.allCases, id: \.self) { role in
            Button("导入\(role.title)文件夹…") { pickFolder(role) }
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
      Text("语音支持 MLX Qwen3-ASR，文字支持 MLX Qwen3 指令模型。").font(.caption).foregroundStyle(.secondary)
      Divider()
      if !settings.message.isEmpty { Text(settings.message).textSelection(.enabled).font(.callout) }
      HStack {
        if settings.running {
          ProgressView().controlSize(.small)
          Button("取消") { settings.cancel() }
        }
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
