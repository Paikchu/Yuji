import SwiftUI

struct ShortcutSettings: View {
  @ObservedObject var keys: Hotkeys

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      ForEach(VoiceMode.allCases, id: \.self) { mode in
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text(mode.title).font(.headline)
            Spacer()
            if keys.editor == .recording(mode) {
              Text("请按下新的快捷键").foregroundStyle(.secondary)
              Button("取消") { keys.endEditing() }
            } else {
              Text(keys.bindings[mode]?.title ?? "待设置").font(.body.monospaced())
              Button("更改") { keys.record(mode) }
                .accessibilityLabel("更改" + mode.title + "快捷键")
            }
          }
          if case .conflict(let target, let other) = keys.editor, target == mode {
            Text("这个快捷键已用于" + other.title).font(.callout).foregroundStyle(.red)
          } else if case .confirm(let target, let shortcut) = keys.editor, target == mode,
            let action = shortcut.typingAction
          {
            Text(
              "设为" + mode.title + "键后，单按「" + shortcut.title + "」会启动" + mode.title + "，无法用它" + action
                + "。"
            )
            .font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
              Button("使用 " + shortcut.title) { keys.confirm() }
              Button("取消") { keys.endEditing() }
            }
          }
        }
        Divider()
      }
      HStack {
        if case .recording = keys.editor {
          Text("松开按键完成录入，Esc 取消。").font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        Button("恢复默认") { keys.restoreDefaults() }
      }
      Spacer(minLength: 0)
    }.padding(20)
  }
}
