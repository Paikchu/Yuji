import SwiftUI

struct SkillSettings: View {
  @ObservedObject var store: SkillStore
  @ObservedObject var keys: Hotkeys
  let writer: Writer
  private var voiceShortcut: String { keys.bindings.rewrite?.title ?? "菜单栏的「语音改写与技能」" }
  @State private var selected: UUID?
  @State private var editing: VoiceSkill?
  @State private var deleting = false

  var body: some View {
    HSplitView {
      VStack(alignment: .leading, spacing: 8) {
        List(store.skills, selection: $selected) { skill in
          Text(skill.name).lineLimit(1).tag(skill.id)
        }
        Button {
          edit(VoiceSkill())
        } label: {
          Label("新建技能", systemImage: "plus")
        }.padding(.leading, 10)
        Button { edit(.imageExample) } label: {
          Label("图片处理示例", systemImage: "photo")
        }.padding([.leading, .bottom], 10)
      }
      .frame(minWidth: 150, idealWidth: 185)
      VStack(alignment: .leading, spacing: 14) {
        if let selected, let skill = store[selected] {
          Text(skill.name).font(.title2.bold())
          ShortcutRow(keys: keys, action: .skill(skill.id), shortcut: skill.shortcut)
          if skill.input == .finderPath {
            Label("Finder 文件路径", systemImage: "doc")
            Text("在 Finder 中选中一个文件，再按快捷键或用 \(voiceShortcut) 说出技能名称。结果会复制到剪贴板。")
              .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          } else if skill.input == .pythonCopy {
            Text("在 Finder 选中一个文件，按快捷键或用 \(voiceShortcut) 说出技能名。结果另存到原文件夹。")
              .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let script = skill.pythonProgram { PythonPreview(script: script) }
          } else if skill.input == .imageCopy {
            Label("图片副本", systemImage: "photo.on.rectangle")
            Text("在 Finder 中选中一张图片，按快捷键或用 \(voiceShortcut) 说出技能名称。新 JPG 会保存在原文件夹。")
              .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let code = skill.imageScript, let script = try? ImageScript(code, instruction: skill.instruction) {
              ImageScriptPreview(script: script)
            }
          }
          Text("AI 指令").font(.headline)
          ScrollView {
            Text(skill.instruction).textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          HStack {
            Button("编辑…") { edit(skill) }
            Spacer()
            Button("删除…", role: .destructive) { keys.endEditing(); deleting = true }
          }
        } else {
          Text("保存常用的 AI 指令").font(.title2.bold())
          Text("为技能设置专属快捷键，或用 \(voiceShortcut) 说出技能名称。")
            .foregroundStyle(.secondary)
          Spacer()
        }
      }
      .frame(minWidth: 285, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .padding(18)
    }
    .onAppear { if selected == nil { selected = store.skills.first?.id } }
    .onChange(of: selected) { keys.endEditing() }
    .sheet(item: $editing) { skill in
      SkillEditor(skill: skill, store: store, writer: writer) { updated in
        store.save(updated)
        selected = updated.id
      }
    }
    .alert("删除这个技能？", isPresented: $deleting) {
      Button("删除", role: .destructive) {
        if let selected { store.delete(selected) }
        selected = store.skills.first?.id
      }
      Button("取消", role: .cancel) {}
    }
  }

  private func edit(_ skill: VoiceSkill) {
    keys.endEditing()
    editing = skill
  }
}

private extension VoiceSkill {
  var pythonProgram: PythonScript? {
    guard input == .pythonCopy, let pythonScript else { return nil }
    return try? PythonScript(pythonScript, instruction: instruction)
  }
}

private struct PythonPreview: View {
  let script: PythonScript
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Label("Python · 本地沙盒", systemImage: "chevron.left.forwardslash.chevron.right")
        Spacer()
        Text("另存为 " + script.format.rawValue.uppercased()).foregroundStyle(.secondary)
      }.font(.callout.weight(.medium))
      ScrollView([.vertical, .horizontal]) {
        Text(verbatim: script.code).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
          .fixedSize().padding(8)
      }.frame(height: 126)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }
  }
}

private struct ImageScriptPreview: View {
  let script: ImageScript
  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(script.summary).font(.callout.weight(.medium))
      Text(script.code).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
    }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
      .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
  }
}

private struct SkillEditor: View {
  @State private var skill: VoiceSkill
  @State private var handlesFiles: Bool
  @State private var fileMethod: VoiceSkill.Input
  let store: SkillStore
  let writer: Writer
  let save: (VoiceSkill) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var generation: Task<Void, Never>?
  @State private var error: String?

  init(skill: VoiceSkill, store: SkillStore, writer: Writer, save: @escaping (VoiceSkill) -> Void) {
    _skill = State(initialValue: skill)
    _handlesFiles = State(initialValue: skill.input != .text)
    _fileMethod = State(initialValue: skill.input == .text ? .pythonCopy : skill.input)
    self.store = store
    self.writer = writer
    self.save = save
  }

  // Switching modes should not clear the draft's script until the user saves.
  private var configuredSkill: VoiceSkill {
    var result = skill
    result.input = handlesFiles ? fileMethod : .text
    return result
  }

  private var name: String { skill.name.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var script: ImageScript? {
    guard configuredSkill.input == .imageCopy, let code = skill.imageScript else { return nil }
    return try? ImageScript(code, instruction: skill.instruction)
  }
  private var needsScript: Bool { configuredSkill.processesCopy && script == nil && configuredSkill.pythonProgram == nil }
  private var duplicate: Bool {
    store.skills.contains { $0.id != skill.id && SkillRoute.normalized($0.name) == SkillRoute.normalized(name) }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      TextField("名称", text: $skill.name, prompt: Text("项目周报"))
      VStack(alignment: .leading, spacing: 8) {
        Picker("处理对象", selection: $handlesFiles) {
          Text("文字处理").tag(false)
          Text("文件处理").tag(true)
        }
        if handlesFiles {
          Picker("处理方式", selection: $fileMethod) {
            Text("Finder 文件路径").tag(VoiceSkill.Input.finderPath)
            Text("Python 脚本").tag(VoiceSkill.Input.pythonCopy)
            if skill.input == .imageCopy { Text("旧版图片").tag(VoiceSkill.Input.imageCopy) }
          }
        }
      }
      .pickerStyle(.segmented).disabled(generation != nil)
      Text(inputHint)
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Text("AI 指令").font(.headline)
      TextEditor(text: $skill.instruction).font(.body).frame(minHeight: configuredSkill.processesCopy ? 70 : 115)
        .border(.quaternary).accessibilityLabel("AI 指令")
        .disabled(generation != nil)
      if let script { ImageScriptPreview(script: script) }
      if let script = configuredSkill.pythonProgram { PythonPreview(script: script) }
      if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
      HStack {
        if duplicate { Text("已有同名技能").foregroundStyle(.red) }
        if generation != nil {
          ProgressView().controlSize(.small)
          Text("本地模型正在编写 Python…").foregroundStyle(.secondary)
        }
        Spacer()
        Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
        Button(needsScript ? "生成 Python 脚本" : "保存") {
          skill.name = name
          if needsScript { generate(); return }
          save(configuredSkill)
          dismiss()
        }
        .keyboardShortcut(.defaultAction)
        .disabled(generation != nil || SkillRoute.normalized(name).isEmpty || duplicate
          || skill.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }.frame(width: 475).padding()
      .onChange(of: skill.instruction) { error = nil }
      .onChange(of: configuredSkill.input) { error = nil }
      .onDisappear { generation?.cancel() }
  }

  private var inputHint: String {
    switch configuredSkill.input {
    case .text: "选中一段文字，或直接口述要处理的内容。"
    case .finderPath: "只获取选中文件的完整路径，不读取文件内容。结果会复制到剪贴板。"
    case .pythonCopy: "本地模型编写脚本，在沙盒中处理副本，结果另存到原文件夹。\n支持 JPG、PNG、WebP、TXT、Markdown、CSV 和 JSON。"
    case .imageCopy: "使用原有图片指令另存 JPG。修改指令后将重新生成 Python 脚本。"
    }
  }

  private func generate() {
    guard ModelLibrary.ready else { error = "请先在模型管理中准备好本地模型"; return }
    error = nil
    let instruction = skill.instruction
    generation = Task {
      defer { generation = nil }
      do {
        let result = try await writer.makePythonScript(instruction)
        try Task.checkCancellation()
        if skill.instruction == instruction && configuredSkill.processesCopy {
          fileMethod = .pythonCopy
          skill.pythonScript = result.code
        }
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }
}
