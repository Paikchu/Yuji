import SwiftUI

struct ShortcutSettings: View {
  @ObservedObject var keys: Hotkeys
  @State private var restoreConflict: String?

  var body: some View {
    SettingsPage(.shortcuts) {
      Button("恢复默认") { restoreConflict = keys.restoreDefaults() }
    } content: {
      SettingsForm {
        SettingsGroup {
          ForEach(VoiceMode.allCases, id: \.self) { mode in
            ShortcutRow(keys: keys, action: .voice(mode), shortcut: keys.bindings[mode])
            Divider()
          }
          ShortcutRow(keys: keys, action: .clipboard, shortcut: keys.bindings.clipboard)
        }
        if let restoreConflict {
          Text("请先移除「\(restoreConflict)」占用的快捷键。")
            .font(SettingsStyle.note).foregroundStyle(.red)
        }
        if keys.usesFn {
          FnKeyHint(
            message: "如果按 Fn 会触发系统听写或表情面板，请将地球仪键或 Fn 键设为「不执行任何操作」。",
            linkTitle: "打开键盘设置")
        }
      }
    }
  }
}

struct FnKeyHint: View {
  var message = "将「按下 🌐 键时」（部分键盘显示为「按下 Fn 键时」）设为「不执行任何操作」，以免触发系统听写或表情面板。"
  var linkTitle = "打开「系统设置」中的「键盘」"

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Link(linkTitle, destination: URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
    }
    .font(.callout)
  }
}

struct ShortcutValue: View {
  let shortcut: Shortcut?

  var body: some View {
    if let shortcut {
      Text(shortcut.title).font(SettingsStyle.label).fixedSize(horizontal: false, vertical: true)
    } else {
      Text("未设置").foregroundStyle(.secondary)
    }
  }
}

struct ShortcutRow: View {
  @ObservedObject var keys: Hotkeys
  let action: ShortcutAction
  let shortcut: Shortcut?

  private var title: String {
    switch action {
    case .voice(let mode): mode.title
    case .skill: "快捷键"
    case .clipboard: "剪贴板历史"
    }
  }

  private var labelWidth: CGFloat {
    if case .skill = action { return 58 }
    return 148
  }

  var body: some View {
    VStack(alignment: .leading, spacing: SettingsStyle.controlGap) {
      HStack(spacing: SettingsStyle.controlGap) {
        Text(title).frame(width: labelWidth, alignment: .leading)
        if keys.editor == .recording(action) {
          Text("按下并松开快捷键").foregroundStyle(.secondary)
          Spacer()
          Button("取消") { keys.endEditing() }
        } else {
          ShortcutValue(shortcut: shortcut)
          Spacer()
          if case .skill(let id) = action, shortcut != nil {
            Button("移除") { keys.clearSkillShortcut(id) }
          } else if case .clipboard = action, shortcut != nil {
            Button("移除") { keys.clearClipboardShortcut() }
          }
          Button(shortcut == nil ? "设置" : "更改") { keys.record(action) }
            .accessibilityLabel((shortcut == nil ? "设置" : "更改") + keys.title(action) + "快捷键")
        }
      }
      if case .conflict(let target, let other) = keys.editor, target == action {
        Text("这个快捷键已用于" + keys.title(other)).font(SettingsStyle.note).foregroundStyle(.red)
      } else if case .confirm(let target, let shortcut) = keys.editor, target == action,
        let typing = shortcut.typingAction
      {
        let explanation = "单按「\(shortcut.title)」会启动\(keys.title(action))，无法用它\(typing)。"
        Text(verbatim: explanation)
          .font(SettingsStyle.note).fixedSize(horizontal: false, vertical: true)
        HStack {
          Button("使用 " + shortcut.title) { keys.confirm() }
          Button("取消") { keys.endEditing() }
        }
      }
    }
    .settingsRow()
  }
}
