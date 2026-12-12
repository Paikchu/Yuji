import AppKit
import QuartzCore

enum BarPhase {
  case listening(VoiceMode, prompt: String? = nil, hint: String? = nil)
  case thinking
  case rewriting
  case processing(String)
  case notice(String)
}

struct VoiceSample {
  var level: Float
  var low: Float
  var mid: Float
  var high: Float
  static let silent = VoiceSample(level: 0, low: 0, mid: 0, high: 0)
}

private extension VoiceMode {
  var symbol: NSImage? {
    let name: String
    switch self {
    case .dictate: name = "mic.fill"
    case .translate: name = "translate"
    case .rewrite: name = "square.and.pencil"
    }
    let image = NSImage(systemSymbolName: name, accessibilityDescription: title)
      ?? NSImage(systemSymbolName: "character.bubble", accessibilityDescription: title)
    let config = NSImage.SymbolConfiguration(pointSize: self == .translate ? 13 : 14, weight: .semibold)
      .applying(.init(paletteColors: [.white]))
    return image?.withSymbolConfiguration(config)
  }

  var accent: NSColor {
    switch self {
    case .dictate: BottomPanelStyle.mint
    case .translate: BottomPanelStyle.blue
    case .rewrite: BottomPanelStyle.amber
    }
  }
}

private struct BarContent: Equatable {
  enum Kind { case listening, working, notice }
  let kind: Kind
  let mode: VoiceMode
  let title: String
  let showsSymbol: Bool

  init(_ phase: BarPhase, previous: BarContent?) {
    switch phase {
    case .listening(let mode, let prompt, let hint):
      kind = .listening
      self.mode = mode
      showsSymbol = prompt == nil
      title = prompt ?? (mode.title + (hint.map { "，" + $0 } ?? ""))
    case .thinking:
      kind = .working
      showsSymbol = true
      mode = previous?.mode == .translate ? .translate : .dictate
      title = mode == .translate ? "翻译中" : "整理中"
    case .rewriting:
      kind = .working
      showsSymbol = true
      mode = .rewrite
      title = "改写中"
    case .processing(let message):
      kind = .working
      showsSymbol = false
      mode = previous?.mode ?? .dictate
      title = message
    case .notice(let message):
      kind = .notice
      showsSymbol = false
      mode = .dictate
      title = message
    }
  }

  var accessibilityLabel: String {
    guard kind == .listening else { return title }
    return "正在录音，" + title + "，左侧取消，右侧完成"
  }
}

private struct VoiceMeter {
  // Each column uses a short, fixed delay measured from the centre, independent of refresh rate.
  private static let weights: [CGFloat] = [
    0.24, 0.45, 0.34, 0.77, 0.53, 0.91, 0.67, 1, 0.62, 0.84, 0.51, 0.74, 0.43, 0.5, 0.23,
  ]
  static let count = weights.count
  private var history = Array(repeating: VoiceSample.silent, count: count / 2 + 2)
  private var head = 0
  private var elapsed: CGFloat = 0
  private(set) var levels = Array(repeating: CGFloat.zero, count: count)

  mutating func update(_ sample: VoiceSample, dt: CGFloat, reduceMotion: Bool) {
    elapsed += dt
    while elapsed >= 1 / 60 {
      head = (head + 1) % history.count
      history[head] = sample
      elapsed -= 1 / 60
    }
    for i in levels.indices {
      let offset = i - Self.count / 2
      let delay = reduceMotion ? 0 : abs(offset) + (offset < 0 ? 1 : 0)
      let input = delay == 0 ? sample : history[(head + history.count - delay) % history.count]
      let band: Float
      switch i % 3 {
      case 0: band = input.high
      case 1: band = input.low
      default: band = input.mid
      }
      // The input is already logarithmic. Keep quieter syllables visible without flattening peaks.
      let energy = max(0, CGFloat(input.level * 0.38 + band * 1.28) - 0.04)
      let target = Self.weights[i] * min(1, energy * (0.32 + 0.85 * energy))
      let tau: CGFloat = target > levels[i] ? 0.018 : 0.060
      levels[i] += (target - levels[i]) * (1 - exp(-dt / tau))
    }
  }
}

private final class DisplayLinkProxy: NSObject {
  weak var target: VoiceBar?
  init(_ target: VoiceBar) { self.target = target }
  @objc func tick(_ link: CADisplayLink) { target?.stepFrame(link) }
}

final class VoiceBar: NSView {
  fileprivate static let panelSize = NSSize(width: 320, height: Metrics.height + 2 * BottomPanelPlacement.gap)
  var cancel: () -> Void = {}
  var finish: () -> Void = {}
  var sampleProvider: (() -> VoiceSample)?
  var onFrame: ((Double) -> Void)?

  private enum Metrics {
    static let height = BottomPanelStyle.hitSize
    static let buttonSize = BottomPanelStyle.buttonSize
    static let columnWidth: CGFloat = 2.5
    static let step: CGFloat = 4.5
    static let meterWidth = CGFloat(VoiceMeter.count - 1) * step + columnWidth
    static let font = BottomPanelStyle.font
    static let symbolWidth: CGFloat = 22
  }

  private struct Layout {
    var width: CGFloat
    var titleX: CGFloat
    var titleWidth: CGFloat
    var meterX: CGFloat
    var listening: CGFloat
    var notice: CGFloat
    var symbol: CGFloat

    init(content: BarContent, maxWidth: CGFloat) {
      listening = content.kind == .listening ? 1 : 0
      notice = content.kind == .notice ? 1 : 0
      symbol = content.showsSymbol ? 1 : 0
      let labelWidth = content.showsSymbol ? Metrics.symbolWidth
        : (content.title as NSString).size(withAttributes: [.font: Metrics.font]).width + 1
      let trailing: CGFloat
      switch content.kind {
      case .listening:
        titleX = Metrics.height + 4
        trailing = titleX + 11 + Metrics.meterWidth
      case .working:
        titleX = 16
        trailing = 16 + 10 + 16
      case .notice:
        titleX = 27
        trailing = 16
      }
      width = min(maxWidth, ceil(titleX + labelWidth + trailing))
      titleWidth = max(0, width - titleX - trailing)
      meterX = width - (content.kind == .listening ? titleX + Metrics.meterWidth / 2 : 24)
    }

    func interpolated(to end: Layout, progress: CGFloat) -> Layout {
      func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * progress }
      var result = self
      result.width = mix(width, end.width)
      result.titleX = mix(titleX, end.titleX)
      result.titleWidth = mix(titleWidth, end.titleWidth)
      result.meterX = mix(meterX, end.meterX)
      result.listening = mix(listening, end.listening)
      result.notice = mix(notice, end.notice)
      result.symbol = mix(symbol, end.symbol)
      return result
    }
  }

  private let capsule = CALayer()
  private let surface = CAGradientLayer()
  private let title = CATextLayer()
  private let outgoingTitle = CATextLayer()
  private let modeIcon = CALayer()
  private let columns = (0..<VoiceMeter.count).map { _ in CALayer() }
  private let noticeDot = CALayer()
  private let cancelButton = CAShapeLayer()
  private let finishButton = CAShapeLayer()

  private var content: BarContent?
  private var startLayout: Layout?
  private var endLayout: Layout?
  private var transition: CGFloat = 1
  private var outgoingOpacity: Float = 0
  private var entryProgress: CGFloat = 1
  private var processingTime: CGFloat = 0
  private var meterState = VoiceMeter()
  private var targetSample = VoiceSample.silent
  private var trackingArea: NSTrackingArea?
  private enum Control { case cancel, finish }
  private var hovered: Control? { didSet { if hovered != oldValue { updateButtons() } } }
  private var pressed: Control? { didSet { if pressed != oldValue { updateButtons() } } }
  private var displayLink: CADisplayLink?
  private var lastTickTime: Double = 0
  private var activeRunning = false

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    setupLayers()
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
  }

  required init?(coder: NSCoder) { nil }
  deinit { stopDisplayLink() }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea { removeTrackingArea(trackingArea) }
    let area = NSTrackingArea(
      rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    trackingArea = area
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    updateBackingScale()
    if activeRunning {
      stopDisplayLink()
      startDisplayLink()
    }
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    updateBackingScale()
  }

  private func updateBackingScale() {
    let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    for item in [title, outgoingTitle, modeIcon, cancelButton, finishButton] as [CALayer] {
      item.contentsScale = scale
    }
    if let content, content.showsSymbol { setSymbol(content.mode) }
  }

  private func setSymbol(_ mode: VoiceMode) {
    guard let image = mode.symbol else { return }
    modeIcon.bounds = CGRect(origin: .zero, size: image.size)
    modeIcon.contents = image.layerContents(forContentsScale: modeIcon.contentsScale)
  }

  private func setupLayers() {
    capsule.shadowColor = NSColor.black.cgColor
    capsule.shadowOpacity = Float(BottomPanelStyle.shadowOpacity)
    capsule.shadowRadius = BottomPanelStyle.shadowRadius
    capsule.shadowOffset = CGSize(width: 0, height: -BottomPanelStyle.shadowDrop)
    layer?.addSublayer(capsule)

    surface.cornerRadius = Metrics.height / 2
    surface.masksToBounds = true
    surface.colors = BottomPanelStyle.surface.map(\.cgColor)
    surface.borderWidth = BottomPanelStyle.borderWidth
    surface.borderColor = BottomPanelStyle.border.cgColor
    capsule.addSublayer(surface)

    surface.addSublayer(modeIcon)
    for text in [outgoingTitle, title] {
      text.font = Metrics.font
      text.fontSize = Metrics.font.pointSize
      text.foregroundColor = BottomPanelStyle.foreground.cgColor
      text.truncationMode = .middle
      surface.addSublayer(text)
    }
    for column in columns {
      column.cornerRadius = Metrics.columnWidth / 2
      surface.addSublayer(column)
    }
    noticeDot.cornerRadius = 3
    noticeDot.backgroundColor = VoiceMode.dictate.accent.cgColor
    surface.addSublayer(noticeDot)

    for button in [cancelButton, finishButton] {
      button.bounds = CGRect(x: 0, y: 0, width: Metrics.buttonSize, height: Metrics.buttonSize)
      button.cornerRadius = Metrics.buttonSize / 2
      button.fillColor = nil
      button.lineWidth = 1.7
      button.lineCap = .round
      button.lineJoin = .round
      surface.addSublayer(button)
    }
    let cross = CGMutablePath()
    cross.move(to: CGPoint(x: 8, y: 8))
    cross.addLine(to: CGPoint(x: 16, y: 16))
    cross.move(to: CGPoint(x: 8, y: 16))
    cross.addLine(to: CGPoint(x: 16, y: 8))
    cancelButton.path = cross
    cancelButton.strokeColor = BottomPanelStyle.cancelStroke.cgColor
    cancelButton.backgroundColor = BottomPanelStyle.cancelFill.cgColor

    let check = CGMutablePath()
    check.move(to: CGPoint(x: 6.8, y: 12.2))
    check.addLine(to: CGPoint(x: 10.4, y: 8.5))
    check.addLine(to: CGPoint(x: 17.6, y: 15.9))
    finishButton.path = check
    finishButton.lineWidth = 2
    finishButton.strokeColor = BottomPanelStyle.ink.cgColor
    updateBackingScale()
  }

  func setActive(_ active: Bool) {
    activeRunning = active
    if active {
      startDisplayLink()
    } else {
      stopDisplayLink()
      hovered = nil
      pressed = nil
    }
  }

  private func startDisplayLink() {
    guard displayLink == nil else { return }
    let link = self.displayLink(target: DisplayLinkProxy(self), selector: #selector(DisplayLinkProxy.tick(_:)))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    link.add(to: .main, forMode: .common)
    displayLink = link
  }

  private func stopDisplayLink() {
    displayLink?.invalidate()
    displayLink = nil
    lastTickTime = 0
  }

  private var currentLayout: Layout? {
    guard let startLayout, let endLayout else { return nil }
    if transition == 1 { return endLayout }
    // Make room before a longer title appears, or wait for it to fade before contracting.
    let eased = transition * transition * (3 - 2 * transition)
    let expanding = endLayout.titleWidth > startLayout.titleWidth
    let progress = expanding ? 1 - pow(1 - eased, 2) : eased * eased
    return startLayout.interpolated(to: endLayout, progress: progress)
  }

  func configure(_ phase: BarPhase, animate: Bool) {
    let previous = activeRunning ? content : nil
    let next = BarContent(phase, previous: previous)
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let animated = animate && !reduceMotion
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }

    let layout = Layout(content: next, maxWidth: bounds.width - 24)
    let changed = previous != nil && previous != next
    if changed || previous == nil || !animated {
      startLayout = changed ? currentLayout : layout
      endLayout = layout
      transition = animated && changed ? 0 : 1
      entryProgress = animated && previous == nil ? 0 : 1
      if title.opacity >= outgoingTitle.opacity {
        outgoingTitle.string = title.string
        outgoingTitle.bounds = title.bounds
      }
      outgoingOpacity = max(title.opacity, outgoingTitle.opacity)
      if next.showsSymbol { setSymbol(next.mode) }
      title.string = next.showsSymbol ? nil : next.title
      title.bounds = CGRect(x: 0, y: 0, width: layout.titleWidth, height: 16)
      let accent = next.mode.accent.cgColor
      finishButton.backgroundColor = accent
      for column in columns { column.backgroundColor = accent }
      processingTime = 0
    }
    if previous?.kind != .listening || next.kind != .listening {
      targetSample = .silent
      // Freeze the last shape while it contracts. A fresh capture always starts silent.
      if next.kind == .listening { meterState = VoiceMeter() }
      hovered = nil
      pressed = nil
    }
    content = next
    setAccessibilityLabel(next.accessibilityLabel)
    toolTip = next.kind == .listening ? next.title : nil
    render(reduceMotion: reduceMotion)
    setActive(true)
  }

  func meter(_ input: Float) {
    meter(VoiceSample(level: input, low: input * 1.05, mid: input * 0.94, high: (input - 0.14) * 1.15))
  }

  func meter(_ sample: VoiceSample) {
    targetSample = sample
    if displayLink == nil { advance(dt: 1 / 60) }
  }

  fileprivate func stepFrame(_ link: CADisplayLink) {
    let t = link.targetTimestamp
    let dt = t - (lastTickTime > 0 ? lastTickTime : link.timestamp)
    lastTickTime = t
    onFrame?(t)
    if content?.kind == .listening, let sampleProvider {
      targetSample = sampleProvider()
    }
    advance(dt: max(1 / 240, min(1 / 24, dt)))
  }

  private func advance(dt: CGFloat) {
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let settled = entryProgress == 1 && transition == 1
    entryProgress = reduceMotion ? 1 : min(1, entryProgress + dt / 0.16)
    transition = reduceMotion ? 1 : min(1, transition + dt / 0.24)
    if content?.kind == .listening {
      meterState.update(targetSample, dt: dt, reduceMotion: reduceMotion)
    } else if content?.kind == .working && !reduceMotion {
      processingTime += dt
    }
    render(reduceMotion: reduceMotion, meterOnly: settled)
    if entryProgress == 1, transition == 1, content?.kind == .notice, onFrame == nil {
      stopDisplayLink()
    }
  }

  private func render(reduceMotion: Bool, meterOnly: Bool = false) {
    guard let layout = currentLayout else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }

    renderMeter(layout, reduceMotion: reduceMotion)
    if meterOnly { return }

    let y = Metrics.height / 2
    let width = layout.width
    let remaining = pow(1 - entryProgress, 3)
    let scale = 1 - 0.06 * remaining
    let size = CGSize(width: width, height: Metrics.height)
    if capsule.bounds.size != size {
      capsule.bounds = CGRect(origin: .zero, size: size)
      surface.frame = capsule.bounds
      capsule.shadowPath = CGPath(roundedRect: capsule.bounds, cornerWidth: y, cornerHeight: y, transform: nil)
    }
    capsule.position = CGPoint(x: bounds.midX, y: BottomPanelPlacement.gap + y - 3 * remaining)
    capsule.transform = CATransform3DMakeScale(scale, scale, 1)
    capsule.opacity = Float(1 - 0.75 * remaining)

    // Retain the outgoing text until it fades, without reflowing either label as the capsule moves.
    for text in [title, outgoingTitle] {
      text.position = CGPoint(x: layout.titleX + text.bounds.width / 2, y: y)
    }
    outgoingTitle.opacity = outgoingOpacity * Float(max(0, 1 - transition * 3))
    let room = min(1, max(0, (layout.titleWidth - title.bounds.width + 10) / 8))
    title.opacity = Float(room * max(0, min(1, (transition - 0.36) * 2)))
    modeIcon.position = CGPoint(x: layout.titleX + Metrics.symbolWidth / 2, y: y)
    modeIcon.opacity = Float(max(0, layout.symbol * 2 - 1))
    noticeDot.frame = CGRect(x: 12, y: y - 3, width: 6, height: 6)
    noticeDot.opacity = Float(max(0, layout.notice * 2 - 1))

    let buttons = max(0, layout.listening * 4 - 3)
    cancelButton.position = CGPoint(x: y, y: y)
    finishButton.position = CGPoint(x: width - y, y: y)
    cancelButton.opacity = Float(buttons)
    finishButton.opacity = Float(buttons)
  }

  private func updateButtons() {
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    CATransaction.begin()
    CATransaction.setAnimationDuration(reduceMotion ? 0 : 0.09)
    CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
    cancelButton.backgroundColor = hovered == .cancel
      ? BottomPanelStyle.cancelHover.cgColor
      : BottomPanelStyle.cancelFill.cgColor
    for (button, control) in [(cancelButton, Control.cancel), (finishButton, .finish)] {
      let scale: CGFloat = reduceMotion || hovered != control ? 1 : (pressed == control ? 0.90 : 1.06)
      button.transform = CATransform3DMakeScale(scale, scale, 1)
    }
    CATransaction.commit()
  }

  private func renderMeter(_ layout: Layout, reduceMotion: Bool) {
    let visibility = max(0, 1 - layout.notice * 3)
    let live = layout.listening
    for (i, column) in columns.enumerated() {
      let offset = CGFloat(i - columns.count / 2)
      let central = abs(offset) <= 1
      let pulse = reduceMotion || !central || live == 1
        ? 1 : BottomPanelStyle.pulse(time: processingTime, offset: offset)
      let level = meterState.levels[i]
      let opacity = min(1, 0.74 + level - 0.045 * abs(offset))
      // Retire the outside columns first. The middle three become the processing indicator.
      let fade = min(1, max(0, live * 8 - abs(offset)))
      let alpha = central ? live * opacity + (1 - live) * (0.38 + 0.62 * pulse) : opacity * fade
      column.opacity = Float(visibility * alpha)
      if column.opacity == 0 { continue }
      let diameter = Metrics.columnWidth + (central ? (1 - live) * (1.0 + 0.8 * pulse) : 0)
      let height = diameter + level * 20 * live
      let spacing = Metrics.step + max(0, 1 - live * 3) * 1.5
      column.cornerRadius = diameter / 2
      column.frame = CGRect(
        x: layout.meterX + offset * spacing - diameter / 2,
        y: (Metrics.height - height) / 2, width: diameter, height: height)
    }
  }

  private func control(at event: NSEvent) -> Control? {
    guard activeRunning, content?.kind == .listening, cancelButton.opacity > 0.1 else { return nil }
    let point = convert(event.locationInWindow, from: nil)
    let local = surface.convert(point, from: layer)
    let radius = Metrics.height / 2
    guard abs(local.y - radius) <= radius else { return nil }
    if abs(local.x - cancelButton.position.x) <= radius { return .cancel }
    if abs(local.x - finishButton.position.x) <= radius { return .finish }
    return nil
  }

  override func mouseMoved(with event: NSEvent) { hovered = control(at: event) }
  override func mouseEntered(with event: NSEvent) { hovered = control(at: event) }
  override func mouseExited(with event: NSEvent) { hovered = nil }
  override func mouseDown(with event: NSEvent) {
    pressed = control(at: event)
    hovered = pressed
  }

  override func mouseDragged(with event: NSEvent) { hovered = control(at: event) }

  override func mouseUp(with event: NSEvent) {
    let action = pressed
    pressed = nil
    hovered = control(at: event)
    guard let action, action == hovered else { return }
    switch action {
    case .cancel: cancel()
    case .finish: finish()
    }
  }
}

@MainActor final class VoiceOverlay {
  let panel: NSPanel
  let bar: VoiceBar
  var willShow: ((NSRect) -> Void)?
  private var placement: BottomPanelPlacement?
  private var showingNotice = false
  private var generation = 0

  init() {
    let frame = NSRect(origin: .zero, size: VoiceBar.panelSize)
    panel = NSPanel(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    bar = VoiceBar(frame: frame)
    panel.contentView = bar
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.acceptsMouseMovedEvents = true
    panel.level = .statusBar
    panel.hidesOnDeactivate = false
    panel.isFloatingPanel = true
    panel.collectionBehavior = [
      .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle,
    ]
    panel.isReleasedWhenClosed = false
  }

  private func restoreBar() {
    if panel.contentView !== bar { panel.contentView = bar }
    guard let placement else { return }
    let frame = placement.frame(size: VoiceBar.panelSize, bottomInset: BottomPanelPlacement.gap)
    panel.setFrame(frame, display: false)
  }

  func choose(_ options: [(String, () -> Void)]) {
    generation += 1
    bar.setActive(false)
    panel.ignoresMouseEvents = false
    let width: CGFloat = 245
    let height = CGFloat(44 + options.count * 32)
    let frame = NSRect(x: 0, y: 0, width: width, height: height)
    let content = NSView(frame: frame)
    content.wantsLayer = true
    content.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    content.layer?.cornerRadius = 10
    let title = NSTextField(labelWithString: "选择要运行的技能")
    title.font = .systemFont(ofSize: 13, weight: .semibold)
    title.frame = NSRect(x: 12, y: height - 29, width: width - 24, height: 18)
    content.addSubview(title)
    for (i, option) in options.enumerated() {
      let button = ChoiceButton(frame: NSRect(
        x: 12, y: height - 62 - CGFloat(i * 32), width: width - 24, height: 28))
      button.title = option.0
      button.bezelStyle = .rounded
      button.performChoice = option.1
      button.target = button
      button.action = #selector(ChoiceButton.choose)
      content.addSubview(button)
    }
    panel.contentView = content
    if let placement {
      panel.setFrame(placement.frame(size: frame.size), display: true)
      willShow?(panel.frame)
    }
  }

  func show(_ p: BarPhase, on screen: NSScreen? = nil) {
    generation += 1
    let listening = if case .listening = p { true } else { false }
    panel.ignoresMouseEvents = !listening
    // Follow the pointer for a new recording, then stay on that display until delivery.
    if !panel.isVisible || placement == nil || screen != nil || (showingNotice && listening) {
      placement = BottomPanelPlacement(screen: screen)
    }
    showingNotice = if case .notice = p { true } else { false }
    restoreBar()
    willShow?(panel.frame)
    panel.alphaValue = 1
    bar.configure(p, animate: true)
    if !panel.isVisible { panel.orderFrontRegardless() }
  }

  func finish(_ delivery: DraftDelivery) {
    switch delivery {
    case .inserted, .pasteRequested:
      hide()
    case .unchanged: showNotice("原文未改动")
    case .unverifiedSkillPaste: showNotice("未确认写入，可在识别历史查看")
    case .unverifiedRewriteCopied: showNotice("未确认写回，已复制到剪贴板")
    case .partiallyPasted: showNotice("长稿未完整写入，可在识别历史查看")
    case .copied: showNotice("成稿已复制到剪贴板")
    case .clipboardChanged: showNotice("剪贴板已更改，可在识别历史查看")
    case .copyFailed: showNotice("未能复制到剪贴板")
    }
  }

  func showNotice(_ message: String) {
    show(.notice(message))
    NSAccessibility.post(
      element: panel, notification: .announcementRequested,
      userInfo: [
        .announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
      ])
    let token = generation
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
      guard let self, self.generation == token else { return }
      self.hide()
    }
  }

  func hide() {
    generation += 1
    let token = generation
    bar.setActive(false)
    placement = nil
    NSAnimationContext.runAnimationGroup { c in
      c.duration = 0.10
      panel.animator().alphaValue = 0
    } completionHandler: { [weak self] in
      Task { @MainActor in
        guard let self, self.generation == token else { return }
        self.panel.orderOut(nil)
        self.restoreBar()
        self.panel.alphaValue = 1
      }
    }
  }
}

private final class ChoiceButton: NSButton {
  var performChoice: () -> Void = {}
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  @objc func choose() { performChoice() }
}
