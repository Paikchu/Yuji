import AVFoundation
import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class Windows {
  unowned let owner: VoiceApp
  private var windows: [String: NSWindow] = [:]
  init(owner: VoiceApp) { self.owner = owner }
  private func open<V: View>(_ title: String, _ size: CGSize, @ViewBuilder _ view: () -> V) {
    if let win = windows[title] {
      win.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      return
    }
    let win = NSWindow(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
    )
    win.title = title
    win.isReleasedWhenClosed = false
    win.contentView = NSHostingView(rootView: view())
    win.setContentSize(size)
    win.minSize = NSSize(width: min(size.width, 420), height: min(size.height, 260))
    win.center()
    windows[title] = win
    win.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
  func help() { open("语记", CGSize(width: 470, height: 316)) { HelpView(owner: owner) } }
  func dictionary() {
    open("个人词典", CGSize(width: 500, height: 458)) { DictionaryView(store: owner.lexicon) }
  }
  func result() { open("成稿", CGSize(width: 475, height: 305)) { ResultView(owner: owner) } }
}
struct HelpView: View {
  @ObservedObject var owner: VoiceApp
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Image(systemName: "waveform").font(.largeTitle)
        Text("语记").font(.largeTitle.weight(.semibold))
      }
      Text("语音在这台 Mac 上处理。点进任意文本框，就可以开始说。").foregroundStyle(.secondary)
      Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
        GridRow {
          Text("Fn").font(.body.monospaced().bold())
          Text("开始听写，再按一次完成")
        }
        GridRow {
          Text("Fn + 左 ⇧").font(.body.monospaced().bold())
          Text("中英互译，再按 Fn 完成")
        }
        GridRow {
          Text("Esc").font(.body.monospaced().bold())
          Text("取消本次输入")
        }
      }
      Divider()
      if owner.permissionsReady {
        Label("可以开始使用", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
      } else {
        HStack {
          Button("允许麦克风") { owner.allowMic() }.disabled(
            AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)
          Button("允许辅助功能") { owner.allowAX() }.disabled(AXIsProcessTrusted())
          Button("检查") { owner.checkPermissions() }
        }
      }
      Text("Fn 已被占用时，可用 ⌃⌥空格听写，或 ⌃⌥⇧空格翻译。").font(.caption).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).padding(24)
  }
}
struct ResultView: View {
  @ObservedObject var owner: VoiceApp
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if !owner.notice.isEmpty { Text(owner.notice).foregroundStyle(.secondary) }
      ScrollView {
        Text(owner.lastResult.isEmpty ? "还没有成稿" : owner.lastResult).textSelection(.enabled).frame(
          maxWidth: .infinity, alignment: .leading)
      }.frame(maxHeight: .infinity)
      HStack {
        Spacer()
        Button("复制成稿") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(owner.lastResult, forType: .string)
        }.disabled(owner.lastResult.isEmpty)
      }
    }.padding(20)
  }
}
struct DictionaryView: View {
  @ObservedObject var store: Lexicon
  @State private var filter = ""
  @State private var word = ""
  @State private var edit = ""
  @State private var selected: Int64?
  private var visible: [Term] {
    store.terms.filter {
      filter.isEmpty || $0.word.localizedCaseInsensitiveContains(filter)
        || $0.heard.localizedCaseInsensitiveContains(filter)
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        TextField("添加人名、产品名或缩写", text: $word).onSubmit(add)
        Button("添加", action: add).disabled(word.trimmingCharacters(in: .whitespaces).isEmpty)
      }
      TextField("搜索词典", text: $filter)
      List(visible, selection: $selected) { t in
        HStack {
          Text(t.word)
          Spacer()
          Text(t.manual ? "手动添加" : "从修改中学到").foregroundStyle(.secondary).font(.caption)
        }.tag(t.id)
      }.onChange(of: selected) { _, i in edit = store.terms.first(where: { $0.id == i })?.word ?? ""
      }
      if let selected {
        HStack {
          TextField("正确写法", text: $edit)
          Button("保存") { store.rename(selected, edit) }
          Button("删除") {
            store.delete(selected)
            self.selected = nil
          }
        }
      }
      if let msg = store.storageError { Text(msg).foregroundStyle(.red) }
      HStack {
        Button("导入 CSV…", action: loadFile)
        Menu("学习记录") { Button("清除写作风格偏好") { store.forgetStyle() } }
        Spacer()
        Text("\(store.terms.count) 个词").foregroundStyle(.secondary)
      }
    }.padding(18)
  }
  private func add() {
    store.add([word])
    word = ""
  }
  private func loadFile() {
    let p = NSOpenPanel()
    p.allowedContentTypes = [.commaSeparatedText, .plainText]
    p.allowsMultipleSelection = false
    if p.runModal() == .OK, let url = p.url, let s = try? String(contentsOf: url, encoding: .utf8) {
      store.add(Self.csv(s))
    }
  }
  static func csv(_ input: String) -> [String] {
    var words: [String] = []
    var field = ""
    var first = true
    var quoted = false
    let text = Array(
      input.replacingOccurrences(of: "\u{feff}", with: "").replacingOccurrences(
        of: "\r\n", with: "\n"))
    var i = 0
    while i < text.count {
      let c = text[i]
      if c == "\"" {
        if quoted && i + 1 < text.count && text[i + 1] == "\"" {
          field.append("\"")
          i += 1
        } else {
          quoted.toggle()
        }
      } else if !quoted && (c == "," || c == "\n" || c == "\r") {
        if first { words.append(field) }
        field = ""
        first = c != ","
      } else {
        field.append(c)
      }
      i += 1
    }
    if first { words.append(field) }
    if let first = words.first, ["word", "term", "词条", "词语"].contains(first.lowercased()) {
      words.removeFirst()
    }
    return words
  }
}
