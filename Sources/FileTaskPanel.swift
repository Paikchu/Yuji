import AppKit
import SwiftUI

@MainActor final class FileTaskPanel {
  private let panel: NSPanel
  private static let inset = BottomPanelPlacement.gap
  private let state = FileTaskState()
  private var expiry: Task<Void, Never>?
  private(set) var running: UUID?

  init() {
    panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 268 + 2 * Self.inset, height: 68 + 2 * Self.inset),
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

  func start(_ id: UUID, name: String, input: String? = nil, screen: NSScreen? = nil, cancel: @escaping () -> Void) {
    expiry?.cancel()
    running = id
    state.name = name
    state.input = input
    state.phase = .working(nil)
    state.cancel = { [weak self] in
      guard self?.running == id else { return }
      cancel()
    }
    guard let placement = BottomPanelPlacement(screen: screen) else { return }
    panel.setFrame(placement.frame(size: panel.frame.size, bottomInset: Self.inset), display: true)
    panel.ignoresMouseEvents = false
    panel.orderFrontRegardless()
    panel.displayIfNeeded()
  }

  func update(_ id: UUID, stage: SkillFile.Stage) {
    guard running == id, case .working(let previous) = state.phase else { return }
    // Only a successful save can complete the ring. Older scripts have no measurable total.
    switch stage {
    case .reported(let fraction) where fraction.isFinite && fraction > (previous ?? 0) && fraction <= 1:
      state.phase = .working(min(fraction, 0.99))
    case .saving where previous != nil:
      state.phase = .working(0.99)
    default: break
    }
  }

  enum Outcome { case saved(file: String, size: String), empty(String), failed(String), cancelled }

  func finish(_ id: UUID, _ outcome: Outcome) {
    guard running == id else { return }
    running = nil
    state.cancel = nil
    state.phase = .finished(outcome)
    panel.ignoresMouseEvents = true
    NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [
      .announcement: state.announcement, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
    ])
    let duration: Duration = if case .failed = outcome { .seconds(7) } else { .seconds(3) }
    expiry = Task { [weak self] in
      try? await Task.sleep(for: duration)
      guard !Task.isCancelled else { return }
      self?.panel.orderOut(nil)
    }
  }
}

@MainActor private final class FileTaskState: ObservableObject {
  enum Phase { case working(Double?), finished(FileTaskPanel.Outcome) }
  @Published var name = ""
  @Published var input: String?
  @Published var phase = Phase.working(nil)
  var cancel: (() -> Void)?
  var detail: String {
    switch phase {
    case .working: input ?? ""
    case .finished(.saved(let file, _)): file
    case .finished(.empty(let message)), .finished(.failed(let message)): message
    case .finished(.cancelled): "已取消"
    }
  }
  var announcement: String {
    if case .finished(.saved(let file, let size)) = phase { return name + "，已另存 " + size + "，" + file }
    return name + "，" + detail
  }
  var hasFilename: Bool {
    switch phase {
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
          Text(verbatim: state.name)
            .font(Font(BottomPanelStyle.font))
            .lineLimit(1)
          if case .finished(.saved(_, let size)) = state.phase {
            Text(verbatim: size).font(.system(size: 11)).foregroundStyle(.white.opacity(0.7)).fixedSize()
          }
        }
        if !state.detail.isEmpty {
          detail
            .font(.system(size: 11.5))
            .foregroundStyle(.white.opacity(0.76))
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, 9)
      switch state.phase {
      case .working(let fraction): FileProgressRing(fraction: fraction)
      case .finished(.saved): FileProgressRing(fraction: 1)
      case .finished: Color.clear.frame(width: 10, height: 1)
      }
    }
    .padding(.leading, 9)
    .padding(.trailing, 4)
    .frame(maxWidth: .infinity, minHeight: 52)
    .foregroundStyle(Color(nsColor: BottomPanelStyle.foreground))
    .background(
      LinearGradient(colors: BottomPanelStyle.surface.map { Color(nsColor: $0) },
                     startPoint: .bottom, endPoint: .top), in: Capsule())
    .overlay(Capsule().strokeBorder(Color(nsColor: BottomPanelStyle.border),
                                    lineWidth: BottomPanelStyle.borderWidth))
    .clipShape(Capsule())
    .compositingGroup()
    .shadow(color: .black.opacity(BottomPanelStyle.shadowOpacity),
            radius: BottomPanelStyle.shadowRadius, y: BottomPanelStyle.shadowDrop)
    .frame(maxHeight: .infinity, alignment: .bottom)
    .padding(BottomPanelPlacement.gap)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: state.detail)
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
      switch state.phase {
      case .working:
        Button { state.cancel?() } label: {
          Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
        }
        .buttonStyle(FileCancelStyle())
        .accessibilityLabel("取消任务").help("取消任务")
      case .finished(.saved): badge("checkmark", color: BottomPanelStyle.mint)
      case .finished(.empty): badge("info", color: BottomPanelStyle.blue)
      case .finished(.failed): badge("exclamationmark", color: BottomPanelStyle.amber)
      case .finished(.cancelled): badge("minus", color: .lightGray)
      }
    }
    .frame(width: BottomPanelStyle.hitSize, height: BottomPanelStyle.hitSize)
  }

  private func badge(_ symbol: String, color: NSColor) -> some View {
    Image(systemName: symbol)
      .font(.system(size: 12, weight: .bold))
      .foregroundStyle(Color(nsColor: BottomPanelStyle.ink))
      .frame(width: BottomPanelStyle.buttonSize, height: BottomPanelStyle.buttonSize)
      .background(Color(nsColor: color), in: Circle())
      .accessibilityHidden(true)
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
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private let stroke: CGFloat = 3.5

  private var label: String {
    guard let fraction else { return "正在执行" }
    return fraction < 0.01 ? "<1%" : "\(Int((fraction * 100).rounded()))%"
  }

  var body: some View {
    ZStack {
      Circle().strokeBorder(.white.opacity(0.15), lineWidth: stroke)
      if let fraction {
        // Reports can arrive every 25 ms. Draw the arc and the number from the same sample.
        arc(fraction).rotationEffect(.degrees(-90))
        Text(verbatim: label)
          .font(.system(size: 11, weight: .semibold).monospacedDigit())
      } else {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { tick in
          let seconds = tick.date.timeIntervalSinceReferenceDate
          arc(0.28).rotationEffect(.degrees(reduceMotion ? -90 : seconds * 300))
        }
      }
    }
    .frame(width: 44, height: 44)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("执行进度")
    .accessibilityValue(label)
  }

  private func arc(_ value: Double) -> some View {
    Circle().inset(by: stroke / 2)
      .trim(from: 0, to: value)
      .stroke(Color(nsColor: BottomPanelStyle.mint), style: StrokeStyle(lineWidth: stroke, lineCap: .round))
  }
}
