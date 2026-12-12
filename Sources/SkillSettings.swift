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
        List(store.editorSkills, selection: $selected) { skill in
          HStack {
            Text(skill.name).lineLimit(1)
            Spacer()
            if let preparation = store.preparations[skill.id] {
              if preparation.failed {
                Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                  .accessibilityLabel("生成失败")
              } else {
                ProgressView().controlSize(.small).accessibilityLabel("正在生成功能")
              }
            }
          }.tag(skill.id)
        }
        Button { edit(VoiceSkill()) } label: {
          Label("新建技能", systemImage: "plus")
        }.disabled(store.readOnly).padding([.leading, .bottom], 10)
      }
      .frame(minWidth: 150, idealWidth: 185)
      VStack(alignment: .leading, spacing: 14) {
        if let notice = store.storageNotice {
          Label(notice, systemImage: "exclamationmark.triangle")
            .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        if let selected, let skill = store.editorSkills.first(where: { $0.id == selected }) {
          Text(skill.name).font(.title2.bold())
          if let preparation = store.preparations[selected] {
            if store[selected] != nil {
              Text("修改期间已暂停调用。放弃修改可恢复上一个版本。").font(.callout)
            }
            if let issue = preparation.issue {
              Text(issue).foregroundStyle(.secondary).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
              HStack {
                Button("重新生成") { save(skill) }
                Button("修改要求…") { edit(skill) }
                Button(store[selected] == nil ? "删除草稿" : "放弃修改") { discard(selected) }
              }
            } else {
              HStack {
                Text("正在生成功能，完成后会自动保存。").foregroundStyle(.secondary)
                Spacer()
                Button("停止生成") { store.pause(selected) }
              }
            }
          } else {
            ShortcutRow(keys: keys, action: .skill(skill.id), shortcut: skill.shortcut)
            if skill.input == .file {
              Text(skill.needsGeneration
                ? "请点「编辑」生成功能，原有名称和指令已保留。"
                : "在 Finder 中选中一个文件，再按快捷键或用 \(voiceShortcut) 说出技能名称。结果另存到原文件夹。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
          }
          Text(store.preparations[selected] == nil ? "AI 指令" : "待生效的指令").font(.headline)
          ScrollView {
            Text(skill.instruction).textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          if store.preparations[selected] == nil {
            HStack {
              Button("编辑…") { edit(skill) }
              Spacer()
              Button("删除…", role: .destructive) { keys.endEditing(); deleting = true }
            }
          }
        } else {
          Text("保存常用的 AI 指令").font(.title2.bold())
          Text("用 \(voiceShortcut) 说出要求，语记会按整句话匹配技能。也可以为技能设置专属快捷键。")
            .foregroundStyle(.secondary)
          Spacer()
        }
      }
      .frame(minWidth: 285, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .padding(18)
    }
    .onAppear { if selected == nil { selected = store.editorSkills.first?.id } }
    .onChange(of: selected) { keys.endEditing() }
    .sheet(item: $editing) { skill in
      SkillEditor(skill: skill, store: store, save: save)
    }
    .alert("删除这个技能？", isPresented: $deleting) {
      Button("删除", role: .destructive) {
        if let selected { store.delete(selected) }
        selected = store.editorSkills.first?.id
      }
      Button("取消", role: .cancel) {}
    }
  }

  private func edit(_ skill: VoiceSkill) {
    keys.endEditing()
    editing = skill
  }

  private func discard(_ id: UUID) {
    store.discardPreparation(id)
    if store[id] == nil { selected = store.editorSkills.first?.id }
  }

  private func save(_ skill: VoiceSkill) {
    if skill.input == .file {
      store.prepare(skill) { [writer] instruction in
        guard PythonSandbox.available else { throw VoiceError("内置文件处理组件不可用，请检查安装。") }
        guard ModelLibrary.installed(ModelLibrary.directory(.writer)) else {
          throw VoiceError("请先在模型管理中准备好文字模型。")
        }
        do { return try await writer.makePythonScript(instruction).code }
        catch let error as VoiceError { throw error }
        catch { throw VoiceError("生成未完成，请检查输入格式和文字模型后重试。") }
      }
    } else {
      store.discardPreparation(skill.id)
      store.save(skill)
    }
    selected = skill.id
  }
}

private struct SkillEditor: View {
  @State private var skill: VoiceSkill
  @State private var input: VoiceSkill.Input
  let store: SkillStore
  let save: (VoiceSkill) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var error: String?

  init(skill: VoiceSkill, store: SkillStore, save: @escaping (VoiceSkill) -> Void) {
    _skill = State(initialValue: skill)
    _input = State(initialValue: skill.input)
    self.store = store
    self.save = save
  }

  private var name: String { skill.name.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var duplicate: Bool {
    (store.skills + store.editorSkills).contains {
      $0.id != skill.id && SkillRoute.normalized($0.name) == SkillRoute.normalized(name)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      TextField("名称", text: $skill.name, prompt: Text(input == .file ? "压缩图片" : "项目周报"))
      Picker("处理对象", selection: $input) {
        Text("文字处理").tag(VoiceSkill.Input.text)
        Text("文件处理").tag(VoiceSkill.Input.file)
      }.pickerStyle(.segmented)
      if input == .text {
        Text("选中一段文字，或直接口述要处理的内容。")
          .font(.callout).foregroundStyle(.secondary)
      }
      Text("AI 指令").font(.headline)
      TextEditor(text: $skill.instruction).font(.body).frame(minHeight: 115)
        .border(.quaternary).accessibilityLabel("AI 指令")
      if let error { Text(error).font(.callout).foregroundStyle(.red) }
      HStack {
        if duplicate { Text("已有同名技能").foregroundStyle(.red) }
        Spacer()
        Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
        Button(input == .file ? "生成功能" : "保存") {
          var updated = skill
          updated.name = name
          updated.input = input
          if input == .file && !ModelLibrary.installed(ModelLibrary.directory(.writer)) {
            error = "请先在模型管理中准备好文字模型"
            return
          }
          save(updated)
          dismiss()
        }
        .keyboardShortcut(.defaultAction)
        .disabled(SkillRoute.normalized(name).isEmpty || duplicate
          || skill.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }.frame(width: 475).padding()
      .onChange(of: input) { error = nil }
  }
}
