import AVFoundation
import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class Windows: NSObject, NSWindowDelegate {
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
  func models() {
    open("模型管理", CGSize(width: 560, height: 470)) { ModelSettingsView(settings: owner.modelSettings, owner: owner) }
  }
  func shortcuts() {
    open("快捷键", CGSize(width: 470, height: 310)) { ShortcutSettings(keys: owner.keys) }
    windows["快捷键"]?.delegate = self
  }
  func skills() {
    open("我的技能", CGSize(width: 595, height: 365)) {
      SkillSettings(store: owner.keys.skills, keys: owner.keys)
    }
    windows["我的技能"]?.delegate = self
  }
  func windowDidResignKey(_ notification: Notification) { owner.keys.endEditing() }
  func windowWillClose(_ notification: Notification) {
    owner.keys.endEditing()
    guard let win = notification.object as? NSWindow,
      windows["欢迎使用语记"] === win
    else { return }
    windows.removeValue(forKey: "欢迎使用语记")
  }
  func help() { open("语记", CGSize(width: 470, height: 340)) { HelpView(owner: owner, keys: owner.keys) } }
  func onboarding() {
    if let win = windows["欢迎使用语记"] {
      win.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      return
    }
    let win = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1040, height: 680),
      styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
    win.title = "欢迎使用语记"
    win.titlebarAppearsTransparent = true
    win.titleVisibility = .hidden
    win.isMovableByWindowBackground = true
    win.isReleasedWhenClosed = false
    win.appearance = NSAppearance(named: .aqua)
    win.contentView = NSHostingView(
      rootView: OnboardingView(owner: owner, settings: owner.modelSettings) { [weak win] in
        UserDefaults.standard.set(true, forKey: OnboardingView.completionKey)
        DispatchQueue.main.async { win?.close() }
      })
    win.setContentSize(NSSize(width: 1040, height: 680))
    win.minSize = NSSize(width: 900, height: 640)
    win.center()
    windows["欢迎使用语记"] = win
    win.delegate = self
    win.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
  func dictionary() {
    open("个人词典", CGSize(width: 500, height: 458)) { DictionaryView(store: owner.lexicon) }
  }
  func history() {
    open("识别历史", CGSize(width: 760, height: 465)) { HistoryView(store: owner.lexicon) }
  }
  func result() { open("成稿", CGSize(width: 475, height: 305)) { ResultView(owner: owner) } }
}
struct HelpView: View {
  @ObservedObject var owner: VoiceApp
  @ObservedObject var keys: Hotkeys
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Image(systemName: "waveform").font(.largeTitle)
        Text("语记").font(.largeTitle.weight(.semibold))
      }
      Text("语音在这台 Mac 上处理。点进任意文本框，就可以开始说。").foregroundStyle(.secondary)
      Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
        GridRow {
          Text(keys.bindings.dictate.title).font(.body.monospaced().bold())
          Text("开始听写，再按一次完成")
        }
        GridRow {
          Text(keys.bindings.translate.title).font(.body.monospaced().bold())
          Text("开始中英互译，再按一次完成")
        }
        GridRow {
          Text(keys.bindings.rewrite?.title ?? "菜单栏").font(.body.monospaced().bold())
          Text("语音改写或调用我的技能")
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
      Button("更改快捷键…") { owner.shortcuts() }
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
struct HistoryView: View {
  @ObservedObject var store: Lexicon
  @State private var rows: [RecognitionEntry] = []
  @State private var pages = [Int64.max]
  @State private var selected: Int64?
  @State private var editing: RecognitionEntry?
  @State private var deleting: RecognitionEntry?
  var body: some View {
    HSplitView {
      VStack(alignment: .leading) {
        List(rows.prefix(50), selection: $selected) { entry in
          VStack(alignment: .leading, spacing: 4) {
            Text(entry.latest).lineLimit(2)
            Text(entry.date.formatted(date: .abbreviated, time: .shortened))
              .font(.caption).foregroundStyle(.secondary)
          }.tag(entry.id)
        }
        HStack {
          Button("较新记录") {
            pages.removeLast()
            reload()
          }.disabled(pages.count < 2)
          Button("更早记录") {
            if let last = rows.prefix(50).last {
              pages.append(last.id)
              reload()
            }
          }
          .disabled(rows.count <= 50)
        }.padding(8)
      }.frame(minWidth: 165, idealWidth: 220)
      if let entry = rows.first(where: { $0.id == selected }) {
        VStack(alignment: .leading, spacing: 12) {
          Text(entry.skill ?? (VoiceMode(rawValue: entry.mode) ?? .dictate).title).font(.headline)
          ScrollView {
            VStack(alignment: .leading, spacing: 16) {
              passage(entry.skill != nil ? "输入" : entry.mode == "rewrite" ? "语音指令" : "识别原文", entry.raw)
              if let draft = entry.draft { passage("成稿", draft) }
              if let corrected = entry.corrected { passage("修改后", corrected) }
            }.frame(maxWidth: .infinity, alignment: .leading)
          }
          HStack {
            Button("纠正文字…") { editing = entry }
            Button("复制") {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(entry.latest, forType: .string)
            }
            Spacer()
            Button("删除…") { deleting = entry }
          }
        }.padding(16).frame(minWidth: 245)
      } else {
        Text("还没有识别记录").foregroundStyle(.secondary).frame(maxWidth: .infinity)
      }
    }
    .overlay(alignment: .top) {
      if let error = store.storageError { Text(error).foregroundStyle(.red) }
    }
    .onAppear { reload() }.onChange(of: store.historyRevision) { reload() }
    .sheet(item: $editing) { entry in CorrectionView(store: store, entry: entry) }
    .alert(
      "删除这条识别记录？",
      isPresented: Binding(
        get: { deleting != nil },
        set: { if !$0 { deleting = nil } }), presenting: deleting
    ) { entry in
      Button("删除", role: .destructive) { store.deleteRecord(entry.id) }
      Button("取消", role: .cancel) {}
    }
  }
  private func reload() {
    rows = store.history(before: pages.last!)
    if rows.isEmpty && pages.count > 1 {
      pages.removeLast()
      reload()
      return
    }
    if !rows.contains(where: { $0.id == selected }) { selected = rows.first?.id }
  }
  private func passage(_ title: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(title).font(.caption).foregroundStyle(.secondary)
      Text(value).textSelection(.enabled)
    }
  }
}
private struct CorrectionView: View {
  @ObservedObject var store: Lexicon
  let entry: RecognitionEntry
  @Environment(\.dismiss) private var dismiss
  @State private var text: String
  @State private var remember = false
  init(store: Lexicon, entry: RecognitionEntry) {
    self.store = store
    self.entry = entry
    _text = State(initialValue: entry.latest)
  }
  private var name: String? {
    guard entry.mode == "dictate", text != entry.latest else { return nil }
    let (old, new) = Lexicon.difference(entry.latest, text)
    let word = new.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !old.isEmpty, (1...32).contains(word.count),
      word.contains(where: { $0.isLetter }),
      word.allSatisfy({ $0.isLetter || $0.isNumber || "-_+#.".contains($0) })
    else { return nil }
    return word
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("纠正文字").font(.headline)
      TextEditor(text: $text).font(.body).frame(minHeight: 110)
      if let name { Toggle("将「" + name + "」记入个人词典", isOn: $remember) }
      HStack {
        Spacer()
        Button("取消") { dismiss() }
        Button("保存") {
          store.correct(
            id: entry.id, original: entry.latest, corrected: text, app: entry.app,
            learn: entry.mode == "dictate", preferredName: remember ? name : nil)
          dismiss()
        }.disabled(
          text == entry.latest || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }.frame(width: 420).padding()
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
          VStack(alignment: .leading) {
            Text(t.word)
            if !t.heard.isEmpty {
              Text("曾识别为 " + t.heard).font(.caption).foregroundStyle(.secondary)
            }
          }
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
