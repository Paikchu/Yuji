import AVFoundation
import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum SettingsPane: String, CaseIterable, Identifiable {
  case permissions = "使用与权限"
  case models = "模型管理"
  case shortcuts = "快捷键"
  case skills = "我的技能"
  case dictionary = "个人词典"
  case history = "识别历史"
  case result = "上次成稿"

  var id: Self { self }
  var symbol: String {
    switch self {
    case .permissions: "hand.raised"
    case .models: "arrow.down.circle"
    case .shortcuts: "keyboard"
    case .skills: "sparkles"
    case .dictionary: "text.book.closed"
    case .history: "clock.arrow.circlepath"
    case .result: "doc.text"
    }
  }
}

@MainActor private final class SettingsSelection: ObservableObject {
  @Published var pane: SettingsPane = .permissions
}

@MainActor final class Windows: NSObject, NSWindowDelegate {
  unowned let owner: VoiceApp
  private let settingsSelection = SettingsSelection()
  private var paneAfterSheet: SettingsPane?
  private var settingsWindow: NSWindow?
  private var onboardingWindow: NSWindow?

  init(owner: VoiceApp) { self.owner = owner }

  func settings(_ pane: SettingsPane? = nil) {
    owner.finishEdits()
    if let pane {
      if settingsWindow?.attachedSheet != nil {
        paneAfterSheet = pane
      } else {
        settingsSelection.pane = pane
      }
    }
    if let settingsWindow {
      show(settingsWindow)
      return
    }
    let size = NSSize(width: 860, height: 550)
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    window.title = "设置"
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(
      rootView: SettingsView(owner: owner, selection: settingsSelection))
    window.setContentSize(size)
    window.contentMinSize = NSSize(width: 710, height: 460)
    window.center()
    window.delegate = self
    settingsWindow = window
    show(window)
  }

  func onboarding() {
    if let onboardingWindow {
      show(onboardingWindow)
      return
    }
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: OnboardingView.windowSize),
      styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
    window.title = "欢迎使用语记"
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.isMovableByWindowBackground = true
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(
      rootView: OnboardingView(owner: owner, settings: owner.modelSettings, keys: owner.keys) { [weak window] in
        DispatchQueue.main.async { window?.close() }
      })
    window.setContentSize(OnboardingView.windowSize)
    window.center()
    window.delegate = self
    onboardingWindow = window
    show(window)
  }

  func windowDidResignKey(_ notification: Notification) {
    if notification.object as? NSWindow === settingsWindow { owner.keys.endEditing() }
  }

  func windowDidEndSheet(_ notification: Notification) {
    guard notification.object as? NSWindow === settingsWindow, let paneAfterSheet else { return }
    self.paneAfterSheet = nil
    settingsSelection.pane = paneAfterSheet
  }

  func windowWillClose(_ notification: Notification) {
    if notification.object as? NSWindow === onboardingWindow { onboardingWindow = nil }
    if notification.object as? NSWindow === settingsWindow { owner.keys.endEditing() }
  }

  private func show(_ window: NSWindow) {
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
}

private struct SettingsView: View {
  let owner: VoiceApp
  @ObservedObject var selection: SettingsSelection

  var body: some View {
    HStack(spacing: 0) {
      List(selection: Binding<SettingsPane?>(
        get: { selection.pane },
        set: { if let pane = $0 { selection.pane = pane } }
      )) {
        ForEach(SettingsPane.allCases) { pane in
          Label(pane.rawValue, systemImage: pane.symbol).tag(pane)
        }
      }
      .listStyle(.sidebar)
      .frame(width: 172)
      Divider()
      detail
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    .onChange(of: selection.pane) { owner.keys.endEditing() }
  }

  @ViewBuilder private var detail: some View {
    switch selection.pane {
    case .permissions:
      HelpView(owner: owner, keys: owner.keys) { selection.pane = .shortcuts }
    case .models:
      ModelSettingsView(settings: owner.modelSettings, owner: owner)
        .onAppear { owner.modelSettings.reload() }
    case .shortcuts:
      ShortcutSettings(keys: owner.keys)
    case .skills:
      SkillSettings(store: owner.keys.skills, keys: owner.keys)
    case .dictionary:
      DictionaryView(store: owner.lexicon)
    case .history:
      HistoryView(store: owner.lexicon)
    case .result:
      ResultView(owner: owner)
    }
  }
}

struct HelpView: View {
  @ObservedObject var owner: VoiceApp
  @ObservedObject var keys: Hotkeys
  let onEditShortcuts: () -> Void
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
      Button("更改快捷键…", action: onEditShortcuts)
    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(24)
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
