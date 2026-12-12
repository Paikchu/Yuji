import SwiftUI

struct SkillSettings: View {
  @ObservedObject var store: SkillStore
  @ObservedObject var keys: Hotkeys
  private var voiceShortcut: String { keys.bindings.rewrite?.title ?? "菜单栏的「语音改写」" }
  @State private var selected: UUID?
  @State private var editing: VoiceSkill?
  @State private var deleting = false

  var body: some View {
    SettingsPage(.skills) {
      Button("新建技能…") { edit(VoiceSkill()) }
    } content: {
      if store.skills.isEmpty {
        SettingsEmptyState(title: "还没有技能", hint: "新建技能后，用 \(voiceShortcut) 说出技能名称即可调用。")
      } else {
        SettingsSplit {
          List(store.skills, selection: $selected) { skill in
            Text(skill.name).lineLimit(1).help(skill.name)
              .frame(minHeight: 30).tag(skill.id)
          }
        } detail: {
          if let selected, let skill = store[selected] {
            VStack(alignment: .leading, spacing: SettingsStyle.sectionGap) {
              ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                  Text(skill.name).font(.headline).textSelection(.enabled)
                  ShortcutRow(keys: keys, action: .skill(skill.id), shortcut: skill.shortcut)
                  Divider()
                  Text("技能指令").settingsNote()
                  Text(skill.instruction).lineSpacing(3).textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
              }
              HStack {
                Button("编辑…") { edit(skill) }
                Spacer()
                Button("删除…", role: .destructive) { keys.endEditing(); deleting = true }
              }
            }
          } else {
            Text("选择一个技能查看指令").foregroundStyle(.secondary)
          }
        }
      }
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
    SettingsSheet(store[skill.id] == nil ? "新建技能" : "编辑技能") {
      TextField("技能名称", text: $skill.name, prompt: Text("技能名称，例如「整理周报」"))
      Text("技能指令").font(SettingsStyle.label)
      TextEditor(text: $skill.instruction).settingsEditor().accessibilityLabel("技能指令")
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
    }
  }
}
