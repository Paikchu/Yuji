import AppKit
import SwiftUI

@MainActor final class ModelSettings: ObservableObject {
  @Published private(set) var entries: [LibraryModel] = []
  @Published var choices: [ModelRole: String] = [:] {
    didSet { if choices != oldValue { operationMessage = "" } }
  }
  @Published private var operationMessage = ""
  @Published private var catalogError: String?
  var message: String { catalogError ?? operationMessage }
  @Published private(set) var progress: Double?
  enum Operation { case preparing, removing }
  @Published private(set) var operation: Operation?
  var running: Bool { operation != nil }

  private(set) var activeIDs: [ModelRole: String] = [:]
  @Published private(set) var localModels: [LocalModel] = []
  private var defaultModels: [LibraryModel] = []
  private let installer = ModelInstaller()
  private var job: Task<Void, Never>?

  func reload() {
    guard !running else { return }
    do {
      defaultModels = try ModelLibrary.defaults()
      entries = try ModelLibrary.entries()
      refreshInstallations()
      for role in ModelRole.allCases {
        let group = entries.filter { $0.role == role }
        let ids = [
          choices[role],
          ModelLibrary.selectedID(role),
          activeIDs[role],
          ModelLibrary.recommendedDefault(for: role, in: entries)?.id,
        ]
        choices[role] =
          ids.compactMap { $0 }.first { id in group.contains { $0.id == id } } ?? group.first?.id
      }
      catalogError = nil
    } catch {
      entries = []
      refreshInstallations()
      catalogError = "无法读取模型清单。\n" + error.localizedDescription
    }
  }

  private func refreshInstallations() {
    var selected: [ModelRole: String] = [:]
    for role in ModelRole.allCases { selected[role] = ModelLibrary.selectedID(role) }
    localModels = ModelLibrary.localModels(entries: entries, defaults: defaultModels, selected: selected)
    activeIDs = [:]
    for local in localModels {
      if let role = local.activeRole { activeIDs[role] = local.id }
    }
  }

  func isInstalled(_ model: LibraryModel) -> Bool {
    localModels.contains { $0.id == model.id }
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
    operation = .preparing
    operationMessage = "正在准备模型…"
    progress = nil
    job = Task {
      defer {
        recovery.close()
        refreshInstallations()
        operation = nil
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
    operation = .removing
    operationMessage = "正在移除 \(model.name)…"
    job = Task {
      defer {
        operation = nil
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
        operation = nil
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

  private var selectedModels: [LibraryModel] {
    settings.entries.filter { settings.choices[$0.role] == $0.id }
  }

  private var allActive: Bool {
    selectedModels.count == ModelRole.allCases.count
      && selectedModels.allSatisfy { settings.activeIDs[$0.role] == $0.id }
  }

  private func status(for model: LibraryModel) -> String {
    if settings.activeIDs[model.role] == model.id { return "使用中" }
    if settings.isInstalled(model) { return "已安装" }
    return model.folder != nil ? "待导入" : "待下载"
  }

  private var applyTitle: String {
    if allActive { return "已启用" }
    if selectedModels.contains(where: { $0.repository != nil && !settings.isInstalled($0) }) {
      return "下载并启用"
    }
    return "启用所选模型"
  }

  var body: some View {
    SettingsPage(.models) {
      SettingsForm {
        SettingsGroup("模型选择") {
          ForEach(ModelRole.allCases, id: \.self) { role in
            modelRow(role)
            Divider()
          }
          preparation.settingsRow()
        }
        library
      }
    }
    .sheet(isPresented: $adding) {
      SettingsSheet("添加 Hugging Face 模型") {
        Picker("用途", selection: $role) {
          ForEach(ModelRole.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        TextField("名称", text: $name)
        TextField("公开仓库，例如 mlx-community/模型名", text: $repo)
        TextField("仓库提交编号（40 位）", text: $revision)
        HStack {
          Spacer()
          Button("取消") { adding = false }.keyboardShortcut(.cancelAction)
          Button("添加") {
            settings.add(
              LibraryModel(name: name, role: role, repository: repo, revision: revision))
            adding = false
          }
          .keyboardShortcut(.defaultAction)
          .disabled(name.isEmpty || repo.isEmpty || revision.isEmpty)
        }
      }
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

  private func modelRow(_ role: ModelRole) -> some View {
    let models = settings.entries.filter { $0.role == role }
    return HStack(spacing: SettingsStyle.controlGap) {
      Text(role.title).fixedSize()
      Spacer()
      if models.isEmpty {
        Text("暂无可选模型").foregroundStyle(.secondary)
      } else {
        let selected = selectedModels.first(where: { $0.role == role })
        if let selected { Text(status(for: selected)).settingsNote().fixedSize() }
        Picker(role.title, selection: Binding(
          get: { settings.choices[role] ?? "" }, set: { settings.choices[role] = $0 })
        ) {
          ForEach(models) { model in Text(model.name).tag(model.id) }
        }
        .labelsHidden()
        .frame(width: 232, alignment: .trailing)
        .help(selected?.name ?? role.title)
        .disabled(settings.running)
      }
    }.settingsRow()
  }

  private var preparation: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        if settings.running && settings.progress == nil {
          ProgressView().controlSize(.small)
        }
        if !settings.message.isEmpty {
          Text(settings.message).settingsNote()
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 8)
        if settings.operation == .preparing {
          Button("取消准备") { settings.cancel() }.fixedSize()
        } else {
          Button(applyTitle) { settings.apply(owner) }
            .buttonStyle(.borderedProminent)
            .disabled(settings.running || allActive || selectedModels.count != ModelRole.allCases.count)
        }
      }
      if let value = settings.progress {
        HStack {
          ProgressView(value: value)
          Text(value, format: .percent.precision(.fractionLength(0)))
            .font(SettingsStyle.note.monospacedDigit()).foregroundStyle(.secondary)
        }
      }
    }
  }

  private var library: some View {
    VStack(alignment: .leading, spacing: SettingsStyle.controlGap) {
      HStack {
        Text("模型库").font(.headline).accessibilityAddTraits(.isHeader)
        Spacer()
        Menu("添加模型") {
          Button("从 Hugging Face 添加…") { adding = true }
          ForEach(ModelRole.allCases, id: \.self) { role in
            Button("导入\(role.title)文件夹…") { pickFolder(role) }
          }
        }.fixedSize()
        Menu("清单") {
          Button("编辑本地清单…") {
            NSWorkspace.shared.open(
              [ModelLibrary.catalog],
              withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
              configuration: .init())
          }
          Button("重新读取") { settings.reload() }
        }.fixedSize()
      }.disabled(settings.running)
      SettingsGroup {
        if settings.localModels.isEmpty {
          Text("还没有安装模型").settingsNote().settingsRow()
        } else {
          ForEach(settings.localModels) { local in
            if local.id != settings.localModels.first?.id { Divider() }
            HStack(spacing: SettingsStyle.controlGap) {
              Text(local.name).lineLimit(1).truncationMode(.middle).help(local.name)
              Spacer()
              Text(local.isActive ? "使用中" : "已安装").settingsNote()
              Text(local.sizeText).settingsNote().monospacedDigit()
                .frame(width: 80, alignment: .trailing)
              Group {
                if let model = local.removableModel {
                  Button("移除…") { removing = model }
                } else {
                  Button("打开目录") { NSWorkspace.shared.open(local.directory) }
                    .help("在访达中打开模型文件夹")
                }
              }.frame(width: 80, alignment: .trailing)
            }.settingsRow()
          }
        }
      }.disabled(settings.running)
    }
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
