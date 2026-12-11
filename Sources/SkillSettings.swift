import SwiftUI

struct SkillSettings: View {
  @ObservedObject var store: SkillStore
  @ObservedObject var keys: Hotkeys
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
      SkillEditor(skill: skill, store: store) { updated in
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

private struct SkillEditor: View {
  @State var skill: VoiceSkill
  let store: SkillStore
  let save: (VoiceSkill) -> Void
  @Environment(\.dismiss) private var dismiss

  private var name: String { skill.name.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var duplicate: Bool {
    store.skills.contains { $0.id != skill.id && SkillRoute.normalized($0.name) == SkillRoute.normalized(name) }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      TextField("名称", text: $skill.name, prompt: Text("项目周报"))
      Picker("输入", selection: $skill.input) {
        Text("文字或语音").tag(VoiceSkill.Input.text)
        Text("Finder 文件路径").tag(VoiceSkill.Input.finderPath)
      }.pickerStyle(.segmented)
      if skill.input == .finderPath {
        Text("只把选中文件的完整路径交给技能，不读取文件内容。结果会复制到剪贴板。")
          .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      Text("AI 指令").font(.headline)
      TextEditor(text: $skill.instruction).font(.body).frame(minHeight: 115)
        .border(.quaternary).accessibilityLabel("AI 指令")
      HStack {
        if duplicate { Text("已有同名技能").foregroundStyle(.red) }
        Spacer()
        Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("保存") {
          skill.name = name
          save(skill)
          dismiss()
        }
        .keyboardShortcut(.defaultAction)
        .disabled(SkillRoute.normalized(name).isEmpty || duplicate
          || skill.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }.frame(width: 420).padding()
  }
}
