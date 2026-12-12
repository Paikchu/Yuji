import AppKit
import SwiftUI

@MainActor final class FileTaskPanel {
  private let panel: NSPanel
  private let state = FileTaskState()
  private var expiry: Task<Void, Never>?
  private(set) var running: UUID?

  init() {
    panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 254, height: 84),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
    let view = NSHostingView(rootView: FileTaskView(state: state))
    view.sizingOptions = []
    panel.contentView = view
  }

  // AppKit's screen coordinates start at the lower left, including on secondary displays.
  static func frame(size: NSSize, anchor: NSRect?, visible: NSRect) -> NSRect {
    let center = anchor?.midX ?? (visible.maxX - size.width / 2 - 12)
    let x = min(max(visible.minX + 8, center - size.width / 2), visible.maxX - size.width - 8)
    let top = min(anchor?.minY ?? visible.maxY, visible.maxY)
    return NSRect(x: round(x), y: round(top - size.height - 6), width: size.width, height: size.height)
  }

  func start(_ id: UUID, name: String, input: String? = nil, button: NSStatusBarButton?, cancel: @escaping () -> Void) {
    expiry?.cancel()
    running = id
    state.name = name
    state.input = input
    state.phase = .working(.copying)
    state.cancel = { [weak self] in
      guard self?.running == id else { return }
      cancel()
    }
    let window = button?.window
    let screen = window?.screen ?? NSScreen.main ?? NSScreen.screens.first
    guard let screen else { return }
    let rect = button.flatMap { window?.convertToScreen($0.convert($0.bounds, to: nil)) }
    let anchor = rect.flatMap { screen.frame.intersects($0) ? $0 : nil }
    panel.setFrame(Self.frame(size: panel.frame.size, anchor: anchor, visible: screen.visibleFrame), display: true)
    panel.ignoresMouseEvents = false
    panel.orderFrontRegardless()
    panel.displayIfNeeded()
  }

  func update(_ id: UUID, stage: SkillFile.Stage) {
    guard running == id else { return }
    state.phase = .working(stage)
  }

  enum Outcome { case saved(String), empty(String), failed(String), cancelled }

  func finish(_ id: UUID, _ outcome: Outcome) {
    guard running == id else { return }
    running = nil
    state.cancel = nil
    state.phase = .finished(outcome)
    panel.ignoresMouseEvents = true
    NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [
      .announcement: state.name + "，" + state.detail, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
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
  enum Phase { case working(SkillFile.Stage), finished(FileTaskPanel.Outcome) }
  @Published var name = ""
  @Published var input: String?
  @Published var phase = Phase.working(.copying)
  var cancel: (() -> Void)?
  var detail: String {
    switch phase {
    case .working(.copying): "正在复制文件"
    case .working(.processing): "正在处理副本"
    case .working(.saving): "正在保存结果"
    case .finished(.saved(let message)), .finished(.empty(let message)), .finished(.failed(let message)): message
    case .finished(.cancelled): "已取消"
    }
  }
}

private struct FileTaskView: View {
  @ObservedObject var state: FileTaskState

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 8) {
        switch state.phase {
        case .working: ProgressView().controlSize(.small)
        case .finished(.saved): Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .finished(.empty): Image(systemName: "info.circle").foregroundStyle(.secondary)
        case .finished(.failed): Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
        case .finished(.cancelled): Image(systemName: "minus.circle").foregroundStyle(.secondary)
        }
        Text(verbatim: state.name).font(.headline).lineLimit(1)
        Spacer(minLength: 4)
        if case .working = state.phase {
          Button { state.cancel?() } label: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
              .frame(width: 18, height: 18).contentShape(Rectangle())
          }.buttonStyle(.plain).accessibilityLabel("取消任务").help("取消任务")
        }
      }
      if case .working(let stage) = state.phase {
        HStack {
          Text(state.detail).fixedSize()
          if let input = state.input { Text(verbatim: input).lineLimit(1).truncationMode(.middle) }
          Spacer(minLength: 0)
          Text("\(stage.rawValue) / \(SkillFile.Stage.allCases.count)").monospacedDigit()
        }.font(.caption).foregroundStyle(.secondary)
        HStack(spacing: 3) {
          ForEach(SkillFile.Stage.allCases, id: \.rawValue) { part in
            Capsule().fill(part.rawValue <= stage.rawValue ? Color.accentColor : Color.secondary.opacity(0.2))
          }
        }.frame(height: 4).accessibilityHidden(true)
      } else {
        Text(verbatim: state.detail).font(.callout).foregroundStyle(.secondary)
          .lineLimit(2).truncationMode(.middle).fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.horizontal, 14)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(.quaternary))
  }
}
