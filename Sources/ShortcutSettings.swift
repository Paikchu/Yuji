import SwiftUI

struct ShortcutSettings: View {
  @ObservedObject var keys: Hotkeys
  @State private var restoreConflict: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      ForEach(VoiceMode.allCases, id: \.self) { mode in
        ShortcutRow(keys: keys, action: .voice(mode), shortcut: keys.bindings[mode])
        Divider()
      }
      ShortcutRow(keys: keys, action: .clipboard, shortcut: keys.bindings.clipboard)
      Divider()
      if keys.usesFn { FnKeyHint() }
      HStack {
        if let restoreConflict {
          Text("请先移除「\(restoreConflict)」占用的快捷键。").font(.caption).foregroundStyle(.red)
        }
        Spacer()
        Button("恢复默认") { restoreConflict = keys.restoreDefaults() }
      }
      Spacer(minLength: 0)
    }.padding(20)
  }
}

struct FnKeyHint: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text("将「按下 🌐 键时」（部分键盘显示为「按下 Fn 键时」）设为「不执行任何操作」，以免触发系统听写或表情面板。")
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      Link("打开「系统设置」中的「键盘」",
        destination: URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
    }
    .font(.callout)
  }
}

struct ShortcutRow: View {
  @ObservedObject var keys: Hotkeys
  let action: ShortcutAction
  let shortcut: Shortcut?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        switch action {
        case .voice(let mode): Text(mode.title).font(.headline)
        case .skill: Text("快捷键")
        case .clipboard: Text("快速粘贴").font(.headline)
        }
        Spacer()
        if keys.editor == .recording(action) {
          Text("按下并松开快捷键").foregroundStyle(.secondary)
          Button("取消") { keys.endEditing() }
        } else {
          Text(shortcut?.title ?? "未设置").font(.body.monospaced())
          Button(shortcut == nil ? "设置" : "更改") { keys.record(action) }
            .accessibilityLabel("更改" + keys.title(action) + "快捷键")
          if case .skill(let id) = action, shortcut != nil {
            Button("移除") { keys.clearSkillShortcut(id) }
          } else if case .clipboard = action, shortcut != nil {
            Button("移除") { keys.clearClipboardShortcut() }
          }
        }
      }
      if case .conflict(let target, let other) = keys.editor, target == action {
        Text("这个快捷键已用于" + keys.title(other)).font(.callout).foregroundStyle(.red)
      } else if case .confirm(let target, let shortcut) = keys.editor, target == action,
        let typing = shortcut.typingAction
      {
        let title = keys.title(action)
        let explanation: String = "单按「\(shortcut.title)」会启动\(title)，无法用它\(typing)。"
        Text(verbatim: explanation)
          .font(.callout).fixedSize(horizontal: false, vertical: true)
        HStack {
          Button("使用 " + shortcut.title) { keys.confirm() }
          Button("取消") { keys.endEditing() }
        }
      }
    }
  }
}
