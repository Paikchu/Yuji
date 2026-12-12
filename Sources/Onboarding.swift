import AVFoundation
import AppKit
import SwiftUI

// MARK: - 视觉基调

private enum OnboardingInk {
  static let paperTop = adaptive(0xf1ecdf, 0x242a27)
  static let paperBottom = adaptive(0xe0d9c9, 0x171c1a)
  static let card = adaptive(0xfcfaf5, 0x2c3430)
  static let panel = adaptive(0xfefdfa, 0x343e38)
  static let panelEdge = adaptive(0xffffff, 0x47534b)
  static let glow = adaptive(0xffffff, 0x46534a)
  static let ink = adaptive(0x161e1a, 0xf0eee5)
  static let inkSoft = adaptive(0x56605a, 0xc7cec4)
  static let inkFaint = adaptive(0x626d64, 0xa5b0a6)
  static let green = adaptive(0x315e4f, 0x9cd1b8)
  static let onGreen = adaptive(0xffffff, 0x16251d)
  static let highlight = adaptive(0xe5dbb3, 0x5b5236)
  static let warn = adaptive(0xeedbd0, 0x65483c)
  static let line = ink.opacity(0.14)

  private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
      let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
      return NSColor(
        srgbRed: CGFloat((rgb >> 16) & 0xff) / 255,
        green: CGFloat((rgb >> 8) & 0xff) / 255,
        blue: CGFloat(rgb & 0xff) / 255,
        alpha: 1)
    })
  }
}

private enum OnboardingStep: Int, CaseIterable, Identifiable {
  case welcome, dictate, translate, rewrite, dictionary, permissions, models, done
  var id: Int { rawValue }
  var title: String {
    switch self {
    case .welcome, .done: return ""
    case .dictate: return "说完，就成稿。"
    case .translate: return "说中文，写英文。"
    case .rewrite: return "说一句，改一段。"
    case .dictionary: return "它会记住这个词。"
    case .permissions: return "开启权限。"
    case .models: return "离线模型。"
    }
  }
  var introducesFeatures: Bool {
    (OnboardingStep.dictate.rawValue...OnboardingStep.dictionary.rawValue).contains(rawValue)
  }
}

struct OnboardingView: View {
  static let windowSize = NSSize(width: 820, height: 550)

  @ObservedObject var owner: VoiceApp
  @ObservedObject var settings: ModelSettings
  @ObservedObject var keys: Hotkeys
  let onFinish: () -> Void

  @State private var step: OnboardingStep = .welcome
  @State private var modelsReady = ModelLibrary.ready

  var body: some View {
    ZStack(alignment: .top) {
      backdrop
      VStack(spacing: 0) {
        topBar
        ZStack {
          content
            .id(step)
            .transition(
              .asymmetric(
                insertion: .opacity.combined(with: .offset(x: 26)),
                removal: .opacity.combined(with: .offset(x: -26))))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        footer
      }
      .padding(.top, 36)
      .padding(.horizontal, 44)
      .padding(.bottom, 24)
    }
    .frame(minWidth: Self.windowSize.width, minHeight: Self.windowSize.height)
    .task(id: step) {
      guard step == .models else { return }
      modelsReady = ModelLibrary.ready
      while !modelsReady && !Task.isCancelled {
        do { try await Task.sleep(nanoseconds: 400_000_000) } catch { return }
        modelsReady = ModelLibrary.ready
      }
    }
  }

  // MARK: 骨架

  private var backdrop: some View {
    ZStack {
      LinearGradient(
        colors: [OnboardingInk.paperTop, OnboardingInk.paperBottom],
        startPoint: .top, endPoint: .bottom)
      RadialGradient(
        colors: [OnboardingInk.glow.opacity(0.48), OnboardingInk.glow.opacity(0)],
        center: UnitPoint(x: 0.5, y: 0.06), startRadius: 8, endRadius: 510)
    }
    .ignoresSafeArea()
  }

  private var topBar: some View {
    HStack(spacing: 9) {
      YujiMark()
        .stroke(
          OnboardingInk.green,
          style: StrokeStyle(lineWidth: 4.2, lineCap: .round, lineJoin: .round))
        .frame(width: 25, height: 25)
      Text("语记")
        .font(.system(size: 14, weight: .semibold))
        .tracking(0.8)
        .foregroundStyle(OnboardingInk.ink)
      Spacer(minLength: 0)
      if step.introducesFeatures {
        Button("跳过介绍") { go(.permissions) }
          .buttonStyle(.plain)
          .font(.system(size: 12))
          .foregroundStyle(OnboardingInk.inkFaint)
      }
    }
    .frame(height: 28)
  }

  private var footer: some View {
    HStack(spacing: 16) {
      HStack(spacing: 5) {
        ForEach(OnboardingStep.allCases) { item in
          Capsule(style: .continuous)
            .fill(
              item.rawValue <= step.rawValue
                ? OnboardingInk.ink : OnboardingInk.ink.opacity(0.14)
            )
            .frame(width: item == step ? 22 : 12, height: 3)
        }
      }
      .animation(.easeInOut(duration: 0.3), value: step)
      Spacer(minLength: 0)
      if step != .welcome {
        Button {
          go(OnboardingStep(rawValue: step.rawValue - 1) ?? .welcome)
        } label: {
          Image(systemName: "chevron.left")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(OnboardingInk.inkSoft)
            .frame(width: 40, height: 40)
            .background(Circle().strokeBorder(OnboardingInk.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("上一步")
      }
      Button(primaryLabel, action: primaryAction)
        .buttonStyle(OnboardingPrimaryButton())
        .keyboardShortcut(.defaultAction)
        .disabled(primaryDisabled)
    }
    .padding(.top, 16)
  }

  private var primaryLabel: String {
    switch step {
    case .welcome: return "开始"
    case .permissions: return owner.permissionsReady ? "继续" : "等待授权"
    case .models:
      if modelsReady { return "继续" }
      return settings.running ? "下载中…" : "下载模型"
    case .done: return "开始使用"
    default: return "继续"
    }
  }

  private var primaryDisabled: Bool {
    switch step {
    case .permissions: return !owner.permissionsReady
    case .models: return !modelsReady && settings.running
    default: return false
    }
  }

  private func primaryAction() {
    switch step {
    case .models where !modelsReady:
      if settings.entries.isEmpty { settings.reload() }
      settings.apply(owner)
    case .done:
      onFinish()
    default:
      go(OnboardingStep(rawValue: step.rawValue + 1) ?? .done)
    }
  }

  private func go(_ target: OnboardingStep) {
    withAnimation(.easeInOut(duration: 0.34)) { step = target }
  }

  // MARK: 分步内容

  @ViewBuilder private var content: some View {
    switch step {
    case .welcome:
      welcome
    case .dictate:
      lesson { DictateDemo(shortcut: keys.bindings.dictate) }
    case .translate:
      lesson { TranslateDemo(shortcut: keys.bindings.translate) }
    case .rewrite:
      lesson { RewriteDemo(shortcut: keys.bindings.rewrite) }
    case .dictionary:
      lesson { DictionaryDemo() }
    case .permissions:
      setup { PermissionSetup(owner: owner, usesFn: keys.usesFn) }
    case .models:
      setup(caption: modelsReady ? nil : modelDownloadCaption) {
        ModelSetup(owner: owner, settings: settings, ready: modelsReady)
      }
    case .done:
      finished
    }
  }

  private var welcome: some View {
    VStack(spacing: 20) {
      YujiMark()
        .stroke(
          OnboardingInk.green,
          style: StrokeStyle(lineWidth: 6.8, lineCap: .round, lineJoin: .round))
        .frame(width: 72, height: 72)
      Text("语记")
        .font(.system(size: 42, weight: .semibold))
        .tracking(3)
        .foregroundStyle(OnboardingInk.ink)
      Text("按下 \(keys.bindings.dictate.title)，在光标处听写。")
        .font(.system(size: 16))
        .foregroundStyle(OnboardingInk.inkSoft)
    }
    .padding(.bottom, 20)
  }

  private var finished: some View {
    VStack(spacing: 28) {
      ZStack {
        Circle().fill(OnboardingInk.green.opacity(0.12)).frame(width: 72, height: 72)
        Image(systemName: "checkmark")
          .font(.system(size: 30, weight: .semibold))
          .foregroundStyle(OnboardingInk.green)
      }
      Text("可以开始说了。")
        .font(.system(size: 32, weight: .semibold))
        .foregroundStyle(OnboardingInk.ink)
      HStack(spacing: 24) {
        ShortcutNote(keys: keys.bindings.dictate.keyTitles, title: "听写")
        ShortcutNote(keys: keys.bindings.translate.keyTitles, title: "翻译")
        if let rewrite = keys.bindings.rewrite {
          ShortcutNote(keys: rewrite.keyTitles, title: "改写")
        }
      }
    }
    .padding(.bottom, 12)
  }

  private func lesson<Demo: View>(
    @ViewBuilder demo: () -> Demo
  ) -> some View {
    VStack(spacing: 18) {
      titleBlock(nil)
      DemoStage { demo().frame(maxWidth: 690) }
    }
    .frame(maxWidth: 720)
  }

  private func setup<Content: View>(
    caption: String? = nil, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(spacing: 28) {
      titleBlock(caption)
      content().frame(maxWidth: 580)
    }
    .frame(maxWidth: 720)
  }

  private func titleBlock(_ caption: String?) -> some View {
    VStack(spacing: 9) {
      Text(title)
        .font(.system(size: 31, weight: .semibold))
        .tracking(-0.4)
        .foregroundStyle(OnboardingInk.ink)
      if let caption {
        Text(caption)
          .font(.system(size: 13))
          .foregroundStyle(OnboardingInk.inkSoft)
      }
    }
  }

  private var modelDownloadCaption: String {
    let selected = ModelRole.allCases.compactMap { role -> LibraryModel? in
      settings.entries.first { $0.role == role && $0.id == settings.choices[role] }
        .map { settings.enriched($0) }
    }
    var total: Int64 = 0
    for model in selected {
      if let bytes = model.downloadBytes, bytes > 0 {
        total += bytes
      } else if model.role == .speech {
        total += model.repository?.contains("1.7B") == true ? 1_607_630_579 : 712_778_752
      } else {
        total += 2_278_969_697
      }
    }
    let size = total > 0
      ? ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
      : "3 GB"
    return "约 \(size)，下载后可断网使用。也可稍后在设置中随时切换或清理模型。"
  }

  private var title: String {
    step == .models && modelsReady ? "模型已就绪。" : step.title
  }
}

// MARK: - 功能演示

private struct DictateDemo: View {
  let shortcut: Shortcut
  @State private var phase = 0
  private let first = "嗯，会议定在周四下午三点，"
  private let second = "不对，改到周五下午三点。请带上第二版预算。"
  private let clean = "会议定在周五下午三点，请带上第二版预算。"
  private var listening: Bool { (1...3).contains(phase) }

  var body: some View {
    ZStack(alignment: .topTrailing) {
      MockEditor(app: "备忘录") {
        Group {
          if phase == 0 {
            Text("写在这里…").foregroundStyle(OnboardingInk.inkFaint)
          } else if phase < 4 {
            HStack(alignment: .center, spacing: 3) {
              Text(phase >= 3 ? first + second : phase == 2 ? first : "")
              if listening { Caret() }
            }
          } else {
            Text(clean)
              .padding(.horizontal, 5)
              .padding(.vertical, 2)
              .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                  .fill(OnboardingInk.highlight))
          }
        }
        .font(.system(size: 16))
        .foregroundStyle(OnboardingInk.ink)
        .lineSpacing(5)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      KeyHint(keys: shortcut.keyTitles, active: listening)
        .padding(.top, 18)
        .padding(.trailing, 18)
    }
    .overlay(alignment: .bottom) {
      if listening {
        VoicePill()
          .padding(.bottom, 18)
          .transition(.scale(scale: 0.9).combined(with: .opacity))
      }
    }
    .task { await loop() }
  }

  @MainActor private func loop() async {
    while !Task.isCancelled {
      phase = 0
      guard await onboardingPause(0.9) else { return }
      withAnimation(.easeOut(duration: 0.25)) { phase = 1 }
      guard await onboardingPause(1.5) else { return }
      withAnimation(.easeOut(duration: 0.3)) { phase = 2 }
      guard await onboardingPause(1.8) else { return }
      withAnimation(.easeOut(duration: 0.3)) { phase = 3 }
      guard await onboardingPause(0.9) else { return }
      withAnimation(.easeInOut(duration: 0.35)) { phase = 4 }
      guard await onboardingPause(2.6) else { return }
    }
  }
}

private struct TranslateDemo: View {
  let shortcut: Shortcut
  @State private var phase = 0
  private let chinese = "这周四之前，把第二版预算发给我。"
  private let english = "Send me the second draft of the budget before Thursday."
  private let partial = "Send me the second draft"

  var body: some View {
    VStack(spacing: 16) {
      KeyHint(keys: shortcut.keyTitles, active: phase >= 1)
      HStack(spacing: 18) {
        panel("中文", chinese, muted: false)
        ZStack {
          Circle().fill(OnboardingInk.green).frame(width: 34, height: 34)
          Image(systemName: "arrow.right")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(OnboardingInk.onGreen)
        }
        .opacity(phase >= 2 ? 1 : 0.3)
        .animation(.easeInOut(duration: 0.3), value: phase)
        panel(
          "ENGLISH", phase >= 3 ? english : phase == 2 ? partial : "", muted: phase < 2)
      }
    }
    .task { await loop() }
  }

  private func panel(_ label: String, _ text: String, muted: Bool) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(label)
        .font(.system(size: 9, weight: .semibold))
        .tracking(1.4)
        .foregroundStyle(OnboardingInk.inkFaint)
      if text.isEmpty {
        if phase >= 1 {
          HStack(spacing: 7) {
            ProgressView().controlSize(.small)
            Text("翻译中…").font(.system(size: 13)).foregroundStyle(OnboardingInk.inkFaint)
          }
        }
      } else {
        Text(text)
          .font(.system(size: 16))
          .foregroundStyle(OnboardingInk.ink)
          .lineSpacing(5)
      }
      Spacer(minLength: 0)
    }
    .padding(18)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .fill(OnboardingInk.panel))
    .overlay(
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .strokeBorder(muted ? Color.clear : OnboardingInk.panelEdge, lineWidth: 1))
  }

  @MainActor private func loop() async {
    while !Task.isCancelled {
      phase = 0
      guard await onboardingPause(0.8) else { return }
      withAnimation(.easeOut(duration: 0.25)) { phase = 1 }
      guard await onboardingPause(1.3) else { return }
      withAnimation(.easeOut(duration: 0.3)) { phase = 2 }
      guard await onboardingPause(1.4) else { return }
      withAnimation(.easeOut(duration: 0.35)) { phase = 3 }
      guard await onboardingPause(3.0) else { return }
    }
  }
}

private struct RewriteDemo: View {
  let shortcut: Shortcut?
  @State private var phase = 0
  private let original = "本周我们完成了接口联调、文档更新，并通知了同事。"
  private let rewritten = "本周完成接口联调与文档更新，已通知同事。"

  var body: some View {
    ZStack(alignment: .topTrailing) {
      MockEditor(app: "Pages") {
        if phase >= 3 {
          Text(rewritten)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
              RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(OnboardingInk.highlight))
            .font(.system(size: 16))
            .foregroundStyle(OnboardingInk.ink)
            .lineSpacing(5)
        } else {
          Text(
            highlighted(
              original, original,
              color: phase >= 1 ? OnboardingInk.highlight : .clear)
          )
          .font(.system(size: 16))
          .foregroundStyle(OnboardingInk.ink)
          .lineSpacing(5)
        }
        if phase == 2 {
          CommandBubble(text: "更短、更直接")
            .padding(.top, 6)
            .transition(.opacity.combined(with: .offset(y: 6)))
        }
      }
      Group {
        if let shortcut {
          KeyHint(keys: shortcut.keyTitles, active: phase == 1)
        } else {
          Text("未设置快捷键")
            .font(.system(size: 11))
            .foregroundStyle(OnboardingInk.inkSoft)
        }
      }
        .padding(.top, 18)
        .padding(.trailing, 18)
    }
    .task { await loop() }
  }

  @MainActor private func loop() async {
    while !Task.isCancelled {
      phase = 0
      guard await onboardingPause(1.0) else { return }
      withAnimation(.easeOut(duration: 0.3)) { phase = 1 }
      guard await onboardingPause(1.2) else { return }
      withAnimation(.easeOut(duration: 0.3)) { phase = 2 }
      guard await onboardingPause(1.2) else { return }
      withAnimation(.easeInOut(duration: 0.35)) { phase = 3 }
      guard await onboardingPause(2.8) else { return }
    }
  }
}

private struct DictionaryDemo: View {
  @State private var phase = 0
  private let spoken = "帮我把雨记的引导再看一遍。"
  private var written: String { spoken.replacingOccurrences(of: "雨记", with: "语记") }

  var body: some View {
    HStack(spacing: 16) {
      MockEditor(app: "邮件") {
        if phase >= 2 {
          Text(highlighted(written, "语记", color: OnboardingInk.highlight))
            .font(.system(size: 16))
            .foregroundStyle(OnboardingInk.ink)
        } else {
          Text(
            highlighted(
              spoken, "雨记",
              color: phase >= 1 ? OnboardingInk.warn : .clear))
            .font(.system(size: 16))
            .foregroundStyle(OnboardingInk.ink)
        }
      }
      lexicon
    }
    .task { await loop() }
  }

  private var lexicon: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("个人词典")
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(OnboardingInk.inkFaint)
      if phase >= 2 {
        chip("语记", fresh: true)
          .transition(.opacity.combined(with: .offset(y: 8)))
      }
      Spacer(minLength: 0)
    }
    .padding(18)
    .frame(width: 196, alignment: .leading)
    .frame(maxHeight: .infinity, alignment: .top)
    .background(
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .fill(OnboardingInk.panel))
    .overlay(
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .strokeBorder(OnboardingInk.panelEdge, lineWidth: 1))
  }

  private func chip(_ word: String, fresh: Bool = false) -> some View {
    Text(word)
      .font(.system(size: 12, weight: .medium))
      .foregroundStyle(fresh ? OnboardingInk.green : OnboardingInk.inkSoft)
      .padding(.horizontal, 10)
      .frame(height: 26)
      .background(
        Capsule(style: .continuous)
          .fill(fresh ? OnboardingInk.green.opacity(0.12) : OnboardingInk.card))
      .overlay(
        Capsule(style: .continuous)
          .strokeBorder(fresh ? OnboardingInk.green.opacity(0.25) : OnboardingInk.line, lineWidth: 1))
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  @MainActor private func loop() async {
    while !Task.isCancelled {
      phase = 0
      guard await onboardingPause(1.0) else { return }
      withAnimation(.easeOut(duration: 0.3)) { phase = 1 }
      guard await onboardingPause(1.3) else { return }
      withAnimation(.easeInOut(duration: 0.35)) { phase = 2 }
      guard await onboardingPause(3.0) else { return }
    }
  }
}

// MARK: - 权限与模型

private struct PermissionSetup: View {
  @ObservedObject var owner: VoiceApp
  let usesFn: Bool
  @State private var mic = false
  @State private var accessibility = false

  var body: some View {
    VStack(spacing: 12) {
      PermissionRow(
        icon: "mic.fill", title: "麦克风", caption: "把你说的话写下来",
        granted: mic
      ) { owner.allowMic() }
      PermissionRow(
        icon: "accessibility", title: "辅助功能", caption: "把成稿写进光标处",
        granted: accessibility
      ) { owner.allowAX() }
      if usesFn { FnKeyHint() }
    }
    .task {
      owner.checkPermissions()
      while !Task.isCancelled {
        mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        accessibility = AXIsProcessTrusted()
        do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
      }
    }
  }
}

private struct PermissionRow: View {
  let icon: String
  let title: String
  let caption: String
  let granted: Bool
  let allow: () -> Void

  var body: some View {
    HStack(spacing: 15) {
      ZStack {
        Circle().fill(OnboardingInk.green.opacity(0.10)).frame(width: 42, height: 42)
        Image(systemName: icon)
          .font(.system(size: 15, weight: .medium))
          .foregroundStyle(OnboardingInk.green)
      }
      VStack(alignment: .leading, spacing: 3) {
        Text(title)
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(OnboardingInk.ink)
        Text(caption)
          .font(.system(size: 11))
          .foregroundStyle(OnboardingInk.inkFaint)
      }
      Spacer(minLength: 0)
      if granted {
        HStack(spacing: 5) {
          Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
          Text("已允许").font(.system(size: 12, weight: .medium))
        }
        .foregroundStyle(OnboardingInk.green)
        .transition(.opacity)
      } else {
        Button("允许", action: allow)
          .buttonStyle(OnboardingGhostButton())
      }
    }
    .padding(.horizontal, 20)
    .frame(height: 74)
    .background(
      RoundedRectangle(cornerRadius: 18, style: .continuous)
        .fill(OnboardingInk.card.opacity(0.75)))
    .overlay(
      RoundedRectangle(cornerRadius: 18, style: .continuous)
        .strokeBorder(OnboardingInk.line, lineWidth: 1))
    .animation(.easeInOut(duration: 0.25), value: granted)
  }
}

private struct ModelSetup: View {
  @ObservedObject var owner: VoiceApp
  @ObservedObject var settings: ModelSettings
  let ready: Bool

  var body: some View {
    VStack(spacing: 16) {
      HStack(spacing: 12) {
        modelCard(.speech)
        modelCard(.writer)
      }
      .fixedSize(horizontal: false, vertical: true)
      status
    }
    .onAppear { if settings.entries.isEmpty { settings.reload() } }
  }

  private func modelCard(_ role: ModelRole) -> some View {
    let model = settings.entries.first { $0.role == role && $0.id == settings.choices[role] }
      .map { settings.enriched($0) }
    let writerModels = role == .writer
      ? settings.entries.filter { $0.role == .writer }.map { settings.enriched($0) }
      : []
    let name = model?.name ?? (role == .speech ? "Qwen3-ASR-0.6B" : "Qwen3-4B-Instruct")
    let downloaded = model.map { settings.isInstalled($0) } ?? false
    return VStack(alignment: .leading, spacing: 9) {
      HStack(spacing: 6) {
        Text(role.title)
          .font(.system(size: 10, weight: .medium))
          .foregroundStyle(OnboardingInk.inkFaint)
        Spacer(minLength: 0)
        if role == .writer, writerModels.count > 1, !settings.running {
          Menu {
            ForEach(writerModels) { candidate in
              let suffix = [
                candidate.estimatedDownloadText,
                candidate.recommendedMemoryGB.map { "\($0) GB+" },
              ].compactMap { $0 }.joined(separator: " · ")
              Button {
                settings.choices[.writer] = candidate.id
              } label: {
                let label = suffix.isEmpty ? candidate.name : "\(candidate.name)（\(suffix)）"
                if candidate.id == settings.choices[.writer] {
                  Label(label, systemImage: "checkmark")
                } else {
                  Text(label)
                }
              }
            }
          } label: {
            HStack(spacing: 3) {
              Text("切换预设")
              Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(OnboardingInk.green)
          }
          .menuStyle(.borderlessButton)
          .fixedSize()
        }
      }
      Text(name)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(OnboardingInk.ink)
        .lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)
      if role == .writer, let model {
        let details = [
          model.estimatedDownloadText.map { "约 \($0)" },
          model.recommendedMemoryGB.map { "建议 \($0) GB+ 内存" },
        ].compactMap { $0 }.joined(separator: " · ")
        if !details.isEmpty {
          Text(details)
            .font(.system(size: 10))
            .foregroundStyle(
              ModelLibrary.memoryFit(for: model) == .tight ? Color.orange : OnboardingInk.inkFaint)
            .lineLimit(1)
        }
      }
      HStack(spacing: 5) {
        Image(systemName: downloaded ? "checkmark.circle.fill" : "arrow.down.circle")
        Text(downloaded ? "已下载" : "待下载")
      }
      .font(.system(size: 10, weight: .medium))
      .foregroundStyle(downloaded ? OnboardingInk.green : OnboardingInk.inkFaint)
    }
    .padding(15)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .fill(OnboardingInk.card.opacity(0.75)))
    .overlay(
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .strokeBorder(OnboardingInk.line, lineWidth: 1))
  }

  @ViewBuilder private var status: some View {
    VStack(spacing: 9) {
      if settings.running, let progress = settings.progress {
        HStack(spacing: 12) {
          OnboardingProgressBar(value: progress)
          Text("\(Int((min(max(progress, 0), 1) * 100).rounded()))%")
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(OnboardingInk.inkFaint)
            .frame(width: 34, alignment: .leading)
        }
      } else if settings.running {
        ProgressView().controlSize(.small)
      }
      if settings.running {
        Button("取消下载") { settings.cancel() }
          .buttonStyle(.plain)
          .font(.system(size: 11))
          .foregroundStyle(OnboardingInk.inkFaint)
      }
      if !settings.message.isEmpty {
        Text(settings.message)
          .font(.system(size: 11))
          .foregroundStyle(OnboardingInk.inkSoft)
          .multilineTextAlignment(.center)
          .frame(maxWidth: 460)
          .textSelection(.enabled)
      } else if ready {
        Label("已就绪", systemImage: "checkmark.circle.fill")
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(OnboardingInk.green)
      } else {
        Text("从 Hugging Face 下载，可断点续传。")
          .font(.system(size: 11))
          .foregroundStyle(OnboardingInk.inkFaint)
      }
    }
    .frame(minHeight: 40)
  }
}

// MARK: - 共享元件

private struct DemoStage<Content: View>: View {
  let content: Content

  init(@ViewBuilder content: () -> Content) { self.content = content() }

  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 28, style: .continuous)
        .fill(OnboardingInk.card)
      RoundedRectangle(cornerRadius: 28, style: .continuous)
        .strokeBorder(OnboardingInk.panelEdge.opacity(0.65), lineWidth: 1)
      content
        .padding(20)
    }
    .frame(height: 300)
    .shadow(color: Color.black.opacity(0.07), radius: 26, y: 14)
  }
}

private struct MockEditor<Content: View>: View {
  let app: String
  let content: Content

  init(app: String, @ViewBuilder content: () -> Content) {
    self.app = app
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 6) {
        Image(systemName: "square.and.pencil").font(.system(size: 9, weight: .semibold))
        Text(app).font(.system(size: 10, weight: .medium))
      }
      .foregroundStyle(OnboardingInk.inkFaint)
      content
      Spacer(minLength: 0)
    }
    .padding(22)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .fill(OnboardingInk.panel))
    .overlay(
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .strokeBorder(OnboardingInk.panelEdge, lineWidth: 1))
  }
}

private struct VoicePill: View {
  private static let ivory = Color(red: 0.965, green: 0.949, blue: 0.910)
  private static let jade = Color(red: 0.478, green: 0.788, blue: 0.667)
  private static let pineTop = Color(red: 0.106, green: 0.137, blue: 0.122)
  private static let pineBottom = Color(red: 0.059, green: 0.078, blue: 0.071)

  var body: some View {
    HStack(spacing: 6) {
      Circle()
        .fill(Self.ivory.opacity(0.11))
        .frame(width: 18, height: 18)
        .overlay(
          Image(systemName: "xmark")
            .font(.system(size: 7.5, weight: .bold))
            .foregroundStyle(Self.ivory.opacity(0.92)))
      TwinSilkRibbonPreview(primary: Self.ivory, counter: Self.jade, width: 58, height: 22)
      Circle()
        .fill(Self.ivory)
        .frame(width: 18, height: 18)
        .overlay(
          Image(systemName: "checkmark")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(Self.pineBottom))
    }
    .padding(.horizontal, 5)
    .frame(height: 28)
    .background(
      Capsule(style: .continuous)
        .fill(LinearGradient(colors: [Self.pineTop, Self.pineBottom], startPoint: .top, endPoint: .bottom))
    )
    .overlay(
      Capsule(style: .continuous)
        .strokeBorder(
          LinearGradient(colors: [Self.ivory.opacity(0.24), Self.ivory.opacity(0.05)], startPoint: .top, endPoint: .bottom),
          lineWidth: 0.8
        )
    )
    .shadow(color: Self.jade.opacity(0.22), radius: 10, y: 2)
    .shadow(color: Color.black.opacity(0.26), radius: 14, y: 5)
    .accessibilityLabel("正在录音")
  }
}

private struct TwinSilkRibbonPreview: View {
  let primary: Color
  let counter: Color
  var width: CGFloat = 88
  var height: CGFloat = 26

  var body: some View {
    TimelineView(.animation) { context in
      let t = context.date.timeIntervalSinceReferenceDate
      Canvas { ctx, size in
        let midY = size.height * 0.5
        let maxAmp = size.height * 0.38
        let steps = 40
        let level = 0.42 + 0.34 * sin(t * 2.3) + 0.18 * sin(t * 5.1)

        func path(phaseOffset: Double, sign: Double, freq: Double) -> Path {
          var p = Path()
          for i in 0...steps {
            let u = Double(i) / Double(steps)
            let x = 2 + (size.width - 4) * u
            let env = pow(sin(.pi * u), 1.4)
            let wave = sin(2 * .pi * freq * u - t * 3.8 * sign + phaseOffset)
              + 0.35 * sin(2 * .pi * (freq * 1.7) * u + t * 2.4 * sign)
            let y = midY + maxAmp * CGFloat(env * level * wave * 0.72)
            let pt = CGPoint(x: x, y: y)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
          }
          return p
        }

        let counterPath = path(phaseOffset: 0.7, sign: -1, freq: 2.1)
        let primaryPath = path(phaseOffset: 0.0, sign: 1, freq: 1.8)
        ctx.stroke(counterPath, with: .color(counter.opacity(0.85)), style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
        ctx.stroke(primaryPath, with: .color(primary.opacity(0.95)), style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round))
      }
      .frame(width: width, height: height)
    }
  }
}

private struct Caret: View {
  @State private var visible = true

  var body: some View {
    RoundedRectangle(cornerRadius: 1, style: .continuous)
      .fill(OnboardingInk.green)
      .frame(width: 2, height: 17)
      .opacity(visible ? 1 : 0)
      .onAppear {
        withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) {
          visible = false
        }
      }
  }
}

private struct KeyHint: View {
  let keys: [String]
  var active = false

  var body: some View {
    HStack(spacing: 5) {
      ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
        KeyCap(key, active: active)
      }
    }
  }
}

private struct KeyCap: View {
  let text: String
  var active = false

  init(_ text: String, active: Bool = false) {
    self.text = text
    self.active = active
  }

  var body: some View {
    Text(text)
      .font(.system(size: 11, weight: .semibold, design: .rounded))
      .foregroundStyle(active ? OnboardingInk.onGreen : OnboardingInk.inkSoft)
      .padding(.horizontal, 9)
      .frame(height: 26)
      .background(
        RoundedRectangle(cornerRadius: 7, style: .continuous)
          .fill(active ? OnboardingInk.green : OnboardingInk.card))
      .overlay(
        RoundedRectangle(cornerRadius: 7, style: .continuous)
          .strokeBorder(active ? Color.clear : OnboardingInk.line, lineWidth: 1))
      .shadow(color: Color.black.opacity(active ? 0.10 : 0.06), radius: 2, y: 1)
      .animation(.easeOut(duration: 0.2), value: active)
  }
}

private struct ShortcutNote: View {
  let keys: [String]
  let title: String

  var body: some View {
    VStack(spacing: 9) {
      KeyHint(keys: keys)
      Text(title)
        .font(.system(size: 11))
        .foregroundStyle(OnboardingInk.inkFaint)
    }
  }
}

private struct CommandBubble: View {
  let text: String

  var body: some View {
    HStack(spacing: 8) {
      TwinSilkRibbonPreview(
        primary: OnboardingInk.onGreen,
        counter: OnboardingInk.onGreen.opacity(0.62),
        width: 34,
        height: 16
      )
      Text(text).font(.system(size: 12, weight: .medium))
    }
    .foregroundStyle(OnboardingInk.onGreen)
    .padding(.horizontal, 12)
    .frame(height: 30)
    .background(Capsule(style: .continuous).fill(OnboardingInk.green))
  }
}

private struct OnboardingProgressBar: View {
  let value: Double

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .leading) {
        Capsule(style: .continuous)
          .fill(OnboardingInk.ink.opacity(0.08))
        Capsule(style: .continuous)
          .fill(OnboardingInk.green)
          .frame(width: max(3, geometry.size.width * min(max(value, 0), 1)))
      }
    }
    .frame(width: 340, height: 5)
    .animation(.easeOut(duration: 0.2), value: value)
  }
}

private struct OnboardingPrimaryButton: ButtonStyle {
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 13, weight: .semibold))
      .foregroundStyle(enabled ? OnboardingInk.onGreen : OnboardingInk.inkFaint)
      .padding(.horizontal, 22)
      .frame(height: 42)
      .background(
        Capsule(style: .continuous)
          .fill(
            enabled
              ? OnboardingInk.green.opacity(configuration.isPressed ? 0.82 : 1)
              : OnboardingInk.ink.opacity(0.06)))
      .overlay(
        Capsule(style: .continuous)
          .strokeBorder(enabled ? Color.clear : OnboardingInk.line, lineWidth: 1))
      .scaleEffect(configuration.isPressed ? 0.98 : 1)
      .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
  }
}

private struct OnboardingGhostButton: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 12, weight: .medium))
      .foregroundStyle(OnboardingInk.green)
      .padding(.horizontal, 14)
      .frame(height: 28)
      .background(
        Capsule(style: .continuous)
          .fill(OnboardingInk.green.opacity(configuration.isPressed ? 0.14 : 0.08)))
      .overlay(
        Capsule(style: .continuous)
          .strokeBorder(OnboardingInk.green.opacity(0.22), lineWidth: 1))
  }
}

private struct YujiMark: Shape {
  func path(in rect: CGRect) -> Path {
    let scale = min(rect.width, rect.height) / 100
    var path = Path()
    path.move(to: CGPoint(x: 15, y: 56))
    path.addCurve(
      to: CGPoint(x: 39, y: 23), control1: CGPoint(x: 12, y: 38),
      control2: CGPoint(x: 24, y: 23))
    path.addCurve(
      to: CGPoint(x: 80, y: 58), control1: CGPoint(x: 62, y: 23),
      control2: CGPoint(x: 59, y: 58))
    path.move(to: CGPoint(x: 85, y: 44))
    path.addCurve(
      to: CGPoint(x: 61, y: 77), control1: CGPoint(x: 88, y: 62),
      control2: CGPoint(x: 76, y: 77))
    path.addCurve(
      to: CGPoint(x: 20, y: 42), control1: CGPoint(x: 38, y: 77),
      control2: CGPoint(x: 41, y: 42))
    return path.applying(CGAffineTransform(scaleX: scale, y: scale))
  }
}

// MARK: - 工具

@MainActor private func onboardingPause(_ seconds: Double) async -> Bool {
  do {
    try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    return !Task.isCancelled
  } catch { return false }
}

private func highlighted(_ text: String, _ part: String, color: Color) -> AttributedString {
  var value = AttributedString(text)
  if let range = value.range(of: part) {
    value[range].backgroundColor = color
  }
  return value
}
