import AppKit
import SwiftUI

@MainActor final class FileTaskPanel {
  private let panel: NSPanel
  private static let inset = BottomPanelPlacement.gap
  private let state = FileTaskState()
  private var expiry: Task<Void, Never>?
  private var auditHint: Task<Void, Never>?
  private(set) var running: UUID?

  init() {
    panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: BottomPanelStyle.fileWidth + 2 * Self.inset, height: 68 + 2 * Self.inset),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.acceptsMouseMovedEvents = true
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
    let view = NSHostingView(rootView: FileTaskView(state: state))
    view.sizingOptions = []
    panel.contentView = view
  }

  // A finished task stays visible briefly. Keep the new recording controls in their usual spot.
  func avoidOverlap(with frame: NSRect) {
    guard panel.isVisible, panel.frame.intersects(frame) else { return }
    panel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: frame.maxY + 6))
  }

  func start(_ id: UUID, name: String, input: String? = nil, screen: NSScreen? = nil,
             from voice: VoiceHandoff? = nil, cancel: @escaping () -> Void) {
    expiry?.cancel()
    auditHint?.cancel()
    running = id
    state.download = nil
    state.sourceSize = voice?.size
    state.expanded = voice == nil
    state.name = name
    state.input = input
    state.phase = .working(FileProgress())
    state.cancel = { [weak self] in
      guard self?.running == id else { return }
      cancel()
    }
    show(on: screen, below: voice?.window)
    if voice != nil {
      // Lay out the source-sized frame before expanding. The task can already
      // change its title, progress or outcome while the surface is opening.
      DispatchQueue.main.async { [weak self] in
        guard let self, self.state.sourceSize != nil, !self.state.expanded else { return }
        withAnimation(.easeOut(duration: 0.23)) { self.state.expanded = true }
      }
    }
  }

  private func show(on screen: NSScreen?, below source: NSWindow? = nil) {
    guard let placement = BottomPanelPlacement(screen: screen) else { return }
    panel.setFrame(placement.frame(size: panel.frame.size, bottomInset: Self.inset), display: true)
    panel.ignoresMouseEvents = running == nil
    if let source, source.isVisible {
      panel.order(.below, relativeTo: source.windowNumber)
    } else {
      panel.orderFrontRegardless()
    }
    panel.contentView?.layoutSubtreeIfNeeded()
    panel.displayIfNeeded()
  }

  // Temporary presentation only. The underlying file may still advance while the toast is visible.
  func packageDownload(name: String, fraction: Double?) {
    if running == nil, case .finished(.cancelled) = state.phase, panel.isVisible { return }
    let first = state.download == nil
    let changed = state.download?.name != name
    let value = fraction.flatMap { $0.isFinite && (0...1).contains($0) ? $0 : nil }
    state.download = (name, value)
    if first && running == nil {
      expiry?.cancel()
      show(on: nil)
    }
    if changed {
      NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [
        .announcement: state.announcement, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
      ])
    }
  }

  func packageDownloadEnded() {
    guard state.download != nil else { return }
    if running == nil { panel.orderOut(nil) }
    state.download = nil
  }

  func preparing(_ id: UUID, attempt: Int, limit: Int, count: Int) {
    guard running == id, attempt > 0, attempt <= limit, count > 0 else { return }
    auditHint?.cancel()
    state.phase = .preparing(attempt: attempt, limit: limit, count: count)
  }

  func beginFile(_ id: UUID, name: String, input: String, index: Int, total: Int) {
    guard running == id, index > 0, index <= total else { return }
    auditHint?.cancel()
    state.name = name
    state.input = input
    state.phase = .working(FileProgress(index: index, total: total))
  }

  func update(_ id: UUID, stage: TaskFile.Stage) {
    guard running == id, case .working(var current) = state.phase else { return }
    if stage == .auditing {
      // Most checks finish within a frame. Only change the label for a noticeable wait.
      auditHint?.cancel()
      auditHint = Task { [weak self] in
        do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
        guard let self, self.running == id, case .working(var file) = self.state.phase else { return }
        file.auditing = true
        self.state.phase = .working(file)
      }
      return
    }
    if stage == .saving { auditHint?.cancel() }
    guard current.advance(stage) else { return }
    state.phase = .working(current)
  }

  enum Outcome {
    case saved(file: String, size: String), batch(String, hasFailures: Bool)
    case empty(String), failed(String), cancelled
  }

  func finish(_ id: UUID, _ outcome: Outcome) {
    guard running == id else { return }
    auditHint?.cancel()
    running = nil
    state.cancel = nil
    state.download = nil
    state.phase = .finished(outcome)
    panel.ignoresMouseEvents = true
    NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [
      .announcement: state.announcement, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
    ])
    let duration: Duration = switch outcome {
    case .failed, .batch(_, true): .seconds(7)
    default: .seconds(3)
    }
    expiry = Task { [weak self] in
      try? await Task.sleep(for: duration)
      guard !Task.isCancelled else { return }
      self?.panel.orderOut(nil)
    }
  }
}

struct FileProgress {
  let index: Int
  let total: Int
  var auditing = false
  private var reported: Double?

  init(index: Int = 1, total: Int = 1) {
    self.index = index
    self.total = total
  }

  var fraction: Double? {
    // Until the first measurable report, only previous files have known progress.
    guard index > 1 || reported != nil else { return nil }
    // Only the task's successful result should show 100%.
    return min(0.99, (Double(index - 1) + (reported ?? 0)) / Double(total))
  }

  mutating func advance(_ stage: TaskFile.Stage) -> Bool {
    switch stage {
    case .reported(let fraction) where fraction.isFinite && fraction > (reported ?? 0) && fraction <= 1:
      reported = fraction
    case .saving where auditing || reported != nil:
      auditing = false
      if reported != nil { reported = 1 }
    default: return false
    }
    return true
  }
}

@MainActor private final class FileTaskState: ObservableObject {
  enum Phase {
    case preparing(attempt: Int, limit: Int, count: Int)
    case working(FileProgress)
    case finished(FileTaskPanel.Outcome)
  }
  @Published var name = ""
  @Published var input: String?
  @Published var phase = Phase.working(FileProgress())
  @Published var download: (name: String, fraction: Double?)?
  @Published var sourceSize: CGSize?
  @Published var expanded = true
  var cancel: (() -> Void)?
  var title: String {
    if let download { return download.fraction == 1 ? "正在校验扩展" : "正在下载扩展" }
    if case .preparing(let attempt, _, _) = phase { return attempt == 1 ? "生成脚本" : "修正脚本" }
    if case .working(let file) = phase, file.auditing { return "核对结果" }
    return name
  }
  var counter: String? {
    if download != nil { return nil }
    return switch phase {
    case .preparing(let attempt, let limit, _): "\(attempt)/\(limit) 轮"
    case .working(let file) where file.total > 1: "\(file.index)/\(file.total) 份"
    case .finished(.saved(_, let size)): size
    default: nil
    }
  }
  var detail: String {
    if let download { return download.name }
    return switch phase {
    case .preparing(_, _, let count): "\(count) 个文件"
    case .working: input ?? ""
    case .finished(.saved(let file, _)): file
    case .finished(.batch(let message, _)), .finished(.empty(let message)), .finished(.failed(let message)): message
    case .finished(.cancelled): "已取消"
    }
  }
  var announcement: String {
    if let download { return title + "，" + download.name }
    if case .finished(.saved(let file, let size)) = phase { return name + "，已另存 " + size + "，" + file }
    return name + "，" + detail
  }
  var fraction: Double? {
    if let download { return download.fraction == 1 ? nil : download.fraction }
    if case .working(let file) = phase { return file.fraction }
    return nil
  }
  var outcome: FileTaskPanel.Outcome? {
    guard download == nil, case .finished(let result) = phase else { return nil }
    return result
  }
  var hasFilename: Bool {
    if download != nil { return false }
    return switch phase {
    case .working, .finished(.saved): true
    default: false
    }
  }
}

private struct FileTaskView: View {
  @ObservedObject var state: FileTaskState
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 6) {
      leadingIcon
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(verbatim: state.title)
            .font(Font(BottomPanelStyle.font).weight(.semibold))
            .lineLimit(1)
          if let counter = state.counter {
            Text(verbatim: counter)
              .font(.system(size: 11).monospacedDigit())
              .foregroundStyle(.white.opacity(0.64))
              .lineLimit(1).minimumScaleFactor(0.75).layoutPriority(1)
          }
        }
        if !state.detail.isEmpty {
          detail
            .font(.system(size: 11.5))
            .foregroundStyle(.white.opacity(0.74))
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, 9)
      FileProgressRing(fraction: state.fraction, outcome: state.outcome)
        .accessibilityLabel(state.download == nil ? "文件处理" : state.title)
    }
    .padding(.horizontal, 9)
    .frame(maxWidth: .infinity, minHeight: BottomPanelStyle.fileHeight)
    .foregroundStyle(Color(nsColor: BottomPanelStyle.foreground))
    .modifier(FileSurface(source: state.sourceSize, progress: state.expanded ? 1 : 0))
    .frame(maxHeight: .infinity, alignment: .bottom)
    .padding(BottomPanelPlacement.gap)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: state.hasFilename)
  }

  @ViewBuilder private var detail: some View {
    if state.hasFilename {
      Text(verbatim: state.detail)
        .lineLimit(1).truncationMode(.middle).help(state.detail)
    } else {
      Text(verbatim: state.detail)
        .lineLimit(2).truncationMode(.middle).fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder private var leadingIcon: some View {
    Group {
      if state.cancel != nil {
        Button { state.cancel?() } label: {
          Image(systemName: "xmark").font(.system(size: 11, weight: .medium))
        }
        .buttonStyle(FileCancelStyle())
        .transition(.identity)
        .accessibilityLabel("取消任务").help("取消任务")
      } else {
        Image(systemName: leadingSymbol)
          .font(.system(size: 15, weight: .medium))
          .foregroundStyle(.white.opacity(0.64))
          .accessibilityHidden(true)
      }
    }
    .frame(width: BottomPanelStyle.hitSize, height: BottomPanelStyle.hitSize)
  }

  private var leadingSymbol: String {
    if state.download != nil { return "arrow.down.to.line" }
    if case .batch = state.outcome { return "doc.on.doc" }
    return "doc"
  }
}

private struct FileSurface: ViewModifier, Animatable {
  let source: CGSize?
  var progress: CGFloat
  var animatableData: CGFloat {
    get { progress }
    set { progress = newValue }
  }

  func body(content: Content) -> some View {
    let remaining = 1 - progress
    let width = BottomPanelStyle.fileWidth
    let height = BottomPanelStyle.fileHeight
    let shape = Capsule()
    let horizontal = max(0, width - (source?.width ?? width)) * remaining / 2
    let vertical = max(0, height - (source?.height ?? height)) * remaining
    let scale = max(0.1, 1 - vertical / height)
    content
      .frame(width: (width - 2 * horizontal) / scale)
      .scaleEffect(scale, anchor: .bottom)
      .frame(width: width)
      .opacity(min(1, max(0, (progress - 0.35) / 0.5)))
      .background {
        shape.fill(LinearGradient(colors: BottomPanelStyle.surface.map { Color(nsColor: $0) },
                                  startPoint: .bottom, endPoint: .top))
          .overlay(shape.strokeBorder(Color(nsColor: BottomPanelStyle.border),
                                      lineWidth: BottomPanelStyle.borderWidth))
          .clipShape(shape)
          .shadow(color: .black.opacity(BottomPanelStyle.shadowOpacity),
                  radius: BottomPanelStyle.shadowRadius, y: BottomPanelStyle.shadowDrop)
          .padding(.horizontal, horizontal)
          .padding(.top, vertical)
      }
  }
}

private struct FileCancelStyle: ButtonStyle {
  @State private var hovered = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(Color(nsColor: BottomPanelStyle.cancelStroke))
      .frame(width: BottomPanelStyle.buttonSize, height: BottomPanelStyle.buttonSize)
      .background(Color(nsColor: hovered ? BottomPanelStyle.cancelHover : BottomPanelStyle.cancelFill), in: Circle())
      .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? 0.90 : (hovered ? 1.06 : 1)))
      .frame(width: BottomPanelStyle.hitSize, height: BottomPanelStyle.hitSize)
      .contentShape(Rectangle())
      .onHover { hovered = $0 }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: hovered)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: configuration.isPressed)
  }
}

private struct FileProgressRing: View {
  let fraction: Double?
  let outcome: FileTaskPanel.Outcome?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private let stroke: CGFloat = 2.25

  private var result: (symbol: String, color: NSColor, label: String)? {
    switch outcome {
    case .saved, .batch(_, false): ("checkmark", BottomPanelStyle.mint, "处理完成")
    case .batch(_, true): ("exclamationmark", BottomPanelStyle.amber, "部分失败")
    case .failed: ("exclamationmark", BottomPanelStyle.coral, "处理失败")
    case .empty: ("info", BottomPanelStyle.blue, "没有结果")
    case .cancelled: ("minus", .lightGray, "已取消")
    case nil: nil
    }
  }

  private var label: String {
    if let result { return result.label }
    guard let fraction else { return "正在执行" }
    // A download can report 99.9% before it enters verification.
    return fraction < 0.01 ? "<1%" : "\(min(99, Int((fraction * 100).rounded())))%"
  }

  var body: some View {
    ZStack {
      Circle().strokeBorder(.white.opacity(0.15), lineWidth: stroke)
      if let result {
        Circle().strokeBorder(Color(nsColor: result.color), lineWidth: stroke)
          .transition(.identity)
        Image(systemName: result.symbol)
          .font(.system(size: 15, weight: .bold))
          .foregroundStyle(Color(nsColor: result.color))
          .transition(reduceMotion ? .identity : .asymmetric(
            insertion: .scale(scale: 0.35).combined(with: .opacity), removal: .identity))
      } else if let fraction {
        // Reports can arrive every 25 ms. Draw the arc and the number from the same sample.
        arc(fraction).rotationEffect(.degrees(-90))
          .transition(.identity)
        Text(verbatim: label)
          .font(.system(size: 11, weight: .semibold).monospacedDigit())
          .transition(.identity)
      } else {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { tick in
          let seconds = tick.date.timeIntervalSinceReferenceDate
          arc(0.28).rotationEffect(.degrees(reduceMotion ? -90 : seconds * 300))
        }
        .transition(.identity)
      }
    }
    .frame(width: 34, height: 34)
    .animation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.26), value: outcome != nil)
    .accessibilityElement(children: .ignore)
    .accessibilityValue(label)
  }

  private func arc(_ value: Double) -> some View {
    Circle().inset(by: stroke / 2)
      .trim(from: 0, to: value)
      .stroke(Color(nsColor: BottomPanelStyle.mint), style: StrokeStyle(lineWidth: stroke, lineCap: .round))
  }
}
