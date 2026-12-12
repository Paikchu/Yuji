import AppKit
import QuartzCore

enum BarPhase {
  case listening(VoiceMode, prompt: String? = nil, hint: String? = nil)
  case thinking
  case rewriting
  case fileCommand(String)
  case processing(String)
  case notice(String)
}

// These are stops on the arrow track, not estimates of total time remaining.
enum VoiceStage {
  case recognizing(completed: Int, total: Int)
  case composing
  case delivering

  var stop: CGFloat {
    switch self {
    case .recognizing(let done, let total):
      return total > 0 ? 0.55 * CGFloat(done) / CGFloat(total) : 0
    case .composing: return 0.65
    case .delivering: return 1
    }
  }
}

struct VoiceJourney {
  private(set) var position: CGFloat = 0
  private var start: CGFloat = 0
  private var target: CGFloat = 0
  private var elapsed: CGFloat = 0

  mutating func reach(_ stage: VoiceStage) {
    guard stage.stop > target else { return }
    start = position
    target = stage.stop
    elapsed = 0
  }

  mutating func advance(_ dt: CGFloat) {
    guard position < target else { return }
    elapsed += dt
    let u = min(1, elapsed / 0.24)
    position = u == 1 ? target : start + (target - start) * u * u * (3 - 2 * u)
  }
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
    let config = NSImage.SymbolConfiguration(pointSize: self == .translate ? 11 : 12, weight: .semibold)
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
  enum Kind { case listening, fileCommand, working, notice }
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
      mode = previous?.mode ?? .dictate
      title = mode == .translate ? "翻译中" : (mode == .rewrite ? "改写中" : "整理中")
    case .rewriting:
      kind = .working
      showsSymbol = true
      mode = .rewrite
      title = "改写中"
    case .fileCommand(let label):
      kind = .fileCommand
      mode = .rewrite
      showsSymbol = false
      title = label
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
    if kind == .fileCommand { return "正在识别文件操作，" + title + "，左侧取消" }
    guard kind == .listening else { return title }
    return "正在录音，" + title + "，左侧取消，右侧完成"
  }
}

private struct VoiceMeter {
  // Each column uses a short, fixed delay measured from the centre, independent of refresh rate.
  private static let weights: [CGFloat] = [
    0.24, 0.49, 0.37, 0.78, 0.55, 0.92, 1, 0.61, 0.85, 0.52, 0.74, 0.42, 0.23,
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
      switch (i + 1) % 3 {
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
    static let height: CGFloat = 28
    static let buttonSize: CGFloat = 20
    static let columnWidth: CGFloat = 2
    static let step: CGFloat = 3.5
    static let meterWidth = CGFloat(VoiceMeter.count - 1) * step + columnWidth
    static let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    static let symbolWidth: CGFloat = 20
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
      case .listening, .fileCommand,
           .working where content.showsSymbol:
        titleX = Metrics.height + 3
        trailing = titleX + 8 + Metrics.meterWidth
      case .working:
        titleX = 12
        trailing = 12 + 8 + 14
      case .notice:
        titleX = 23
        trailing = 12
      }
      width = min(maxWidth, 2 * ceil((titleX + labelWidth + trailing) / 2))
      titleWidth = max(0, width - titleX - trailing)
      switch content.kind {
      case .listening: meterX = width - titleX - Metrics.meterWidth / 2
      case .fileCommand: meterX = width - trailing / 2
      default: meterX = width - 19
      }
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
  fileprivate var visibleSize: CGSize { capsule.frame.size }
  private let surface = CAGradientLayer()
  private let title = CATextLayer()
  private let outgoingTitle = CATextLayer()
  private let modeIcon = CALayer()
  private let columns = (0..<VoiceMeter.count).map { _ in CALayer() }
  private let noticeDot = CALayer()
  private let cancelButton = CAShapeLayer()
  private let finishButton = CAShapeLayer()
  private let arrow = CAShapeLayer()
  private let receipt = CATextLayer()
  private var journey = VoiceJourney()
  private var arrival: CGFloat?
  private var dismissAfterReceipt: (() -> Void)?
  private var receiptWidth: CGFloat = 0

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
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    for item in [capsule, surface] + (surface.sublayers ?? []) {
      item.contentsScale = scale
    }
    if let content, content.showsSymbol { setSymbol(content.mode) }
    render(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
  }

  private func setSymbol(_ mode: VoiceMode) {
    guard let image = mode.symbol else { return }
    let scale = modeIcon.contentsScale
    let size = CGSize(width: ceil(image.size.width * scale) / scale,
                      height: ceil(image.size.height * scale) / scale)
    modeIcon.bounds = CGRect(origin: .zero, size: size)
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
    arrow.bounds = cancelButton.bounds
    arrow.cornerRadius = Metrics.buttonSize / 2
    arrow.fillColor = nil
    arrow.lineCap = .round
    arrow.lineJoin = .round
    surface.insertSublayer(arrow, below: finishButton)
    receipt.font = Metrics.font
    receipt.fontSize = Metrics.font.pointSize
    receipt.foregroundColor = BottomPanelStyle.foreground.cgColor
    surface.insertSublayer(receipt, below: finishButton)

    let cross = CGMutablePath()
    cross.move(to: CGPoint(x: 6.5, y: 6.5))
    cross.addLine(to: CGPoint(x: 13.5, y: 13.5))
    cross.move(to: CGPoint(x: 6.5, y: 13.5))
    cross.addLine(to: CGPoint(x: 13.5, y: 6.5))
    cancelButton.path = cross
    cancelButton.strokeColor = BottomPanelStyle.cancelStroke.cgColor
    cancelButton.backgroundColor = BottomPanelStyle.cancelFill.cgColor

    let check = CGMutablePath()
    check.move(to: CGPoint(x: 5.5, y: 10))
    check.addLine(to: CGPoint(x: 8.5, y: 7))
    check.addLine(to: CGPoint(x: 14.5, y: 13))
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
    let previous = activeRunning && arrival == nil ? content : nil
    let wasCompleting = arrival != nil
    arrival = nil
    dismissAfterReceipt = nil
    let next = BarContent(phase, previous: previous)
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let animated = animate && !reduceMotion
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }

    if wasCompleting { finishButton.transform = CATransform3DIdentity }
    let compact = next.kind == .listening || next.kind == .fileCommand
    let maxWidth = compact ? min(BottomPanelStyle.fileWidth, bounds.width - 24) : bounds.width - 24
    let layout = Layout(content: next, maxWidth: maxWidth)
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
      journey = VoiceJourney()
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
    toolTip = compact ? next.title : nil
    render(reduceMotion: reduceMotion)
    setActive(true)
  }

  func reach(_ stage: VoiceStage) {
    guard activeRunning, content?.kind == .working, arrival == nil else { return }
    journey.reach(stage)
    switch stage {
    case .recognizing(let done, let total):
      setAccessibilityLabel("正在识别语音，已完成\(done)段，共\(total)段")
    case .composing: setAccessibilityLabel(content?.title)
    case .delivering: setAccessibilityLabel("正在写入")
    }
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
    } else if content?.kind == .fileCommand {
      processingTime += dt
    } else if content?.kind == .working {
      processingTime += dt
      if processingTime > 0.21 {
        journey.advance(min(dt, processingTime - 0.21))
      }
    }
    render(reduceMotion: reduceMotion, meterOnly: settled)
    if let arrival, processingTime - arrival >= (receiptWidth > 0 ? 1.85 : 0.33) {
      let dismiss = dismissAfterReceipt
      dismissAfterReceipt = nil
      dismiss?()
    }
    if entryProgress == 1, transition == 1, content?.kind == .notice, onFrame == nil {
      stopDisplayLink()
    }
  }

  private func render(reduceMotion: Bool, meterOnly: Bool = false) {
    guard let layout = currentLayout else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }

    if content?.kind == .working, content?.showsSymbol == true {
      renderJourney(layout, reduceMotion: reduceMotion)
      return
    }
    modeIcon.transform = CATransform3DIdentity
    arrow.opacity = 0
    receipt.opacity = 0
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
    // Keep the filename and cancel control still while the waveform settles into three dots.
    let fileCommand = content?.kind == .fileCommand
    outgoingTitle.opacity = fileCommand ? 0 : outgoingOpacity * Float(max(0, 1 - transition * 3))
    let room = min(1, max(0, (layout.titleWidth - title.bounds.width + 10) / 8))
    title.opacity = fileCommand ? 1 : Float(room * max(0, min(1, (transition - 0.36) * 2)))
    let pixels = modeIcon.contentsScale
    let icon = modeIcon.bounds.size
    let iconX = layout.titleX + (Metrics.symbolWidth - icon.width) / 2
    modeIcon.position = CGPoint(
      x: (iconX * pixels).rounded() / pixels + icon.width / 2,
      y: ((y - icon.height / 2) * pixels).rounded() / pixels + icon.height / 2)
    modeIcon.opacity = Float(max(0, layout.symbol * 2 - 1))
    noticeDot.frame = CGRect(x: 10, y: y - 3, width: 6, height: 6)
    noticeDot.opacity = Float(max(0, layout.notice * 2 - 1))

    let buttons = max(0, layout.listening * 4 - 3)
    cancelButton.position = CGPoint(x: y, y: y)
    finishButton.position = CGPoint(x: width - y, y: y)
    cancelButton.opacity = fileCommand ? 1 : Float(buttons)
    finishButton.opacity = Float(buttons)
  }

  func complete(message: String?, dismiss: @escaping () -> Void) {
    if content?.kind != .working || content?.showsSymbol != true {
      configure(.thinking, animate: true)
    }
    let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    // A fast recognizer still gets a full merge. Slow recognition never reaches the check early.
    arrival = reduced ? processingTime : max(0.30, processingTime) + 0.32
    dismissAfterReceipt = dismiss
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    receipt.string = message
    receiptWidth = message.map {
      ceil(($0 as NSString).size(withAttributes: [.font: Metrics.font]).width) + 2
    } ?? 0
    receipt.bounds = CGRect(x: 0, y: 0, width: receiptWidth, height: 16)
    CATransaction.commit()
    setAccessibilityLabel(message ?? "整理完成")
    render(reduceMotion: reduced)
  }

  private func drawArrow(fold: CGFloat, shaft: CGFloat, tint: CGFloat) {
    // The two diagonals start at the exact endpoints of the cancel glyph.
    // Their right ends meet to form the tip, then the stem draws back from it.
    let center = Metrics.buttonSize / 2
    let tip = center + 3.5 + 3.5 * fold
    let tail = center - 3.5 + 4.5 * fold
    let reach = 3.5 + 2.5 * fold
    let gap = 3.5 * (1 - fold)
    let path = CGMutablePath()
    for sign: CGFloat in [-1, 1] {
      path.move(to: CGPoint(x: tail, y: center + sign * reach))
      path.addLine(to: CGPoint(x: tip, y: center - sign * gap))
    }
    if shaft > 0 {
      path.move(to: CGPoint(x: tip, y: center))
      path.addLine(to: CGPoint(x: tip - 14 * shaft, y: center))
    }
    let accent = content?.mode.accent ?? BottomPanelStyle.mint
    arrow.path = path
    arrow.lineWidth = 1.7 + 0.9 * tint
    arrow.strokeColor = BottomPanelStyle.cancelStroke.blended(withFraction: tint, of: accent)?.cgColor
      ?? accent.cgColor
    arrow.backgroundColor = BottomPanelStyle.cancelFill.withAlphaComponent(0.13 * (1 - tint)).cgColor
  }

  private func renderJourney(_ layout: Layout, reduceMotion: Bool) {
    func ease(_ value: CGFloat) -> CGFloat {
      let u = min(1, max(0, value))
      return u * u * (3 - 2 * u)
    }
    let t = processingTime
    let merge = reduceMotion ? 1 : ease(t / 0.24)
    let fold = reduceMotion ? 1 : ease(t / 0.17)
    let shaft = reduceMotion ? 1 : ease((t - 0.105) / 0.16)
    let oldIcon = Float(1 - fold)
    let elapsed = arrival.map { t - $0 } ?? -1
    let land = reduceMotion ? (elapsed >= 0 ? 1.0 : 0.0) : ease(1 + elapsed / 0.32)
    let reveal = reduceMotion ? land : ease((elapsed - 0.12) / 0.25)
    let y = Metrics.height / 2
    let end = layout.width - y
    // Hold at the last confirmed stage. Only a delivery result can close the final gap.
    let travel = reduceMotion ? 0 : (end - y - 44) * journey.position
    let x = y + travel + (end - y - travel) * land
    // Keep the arrow on the left cap and the check fixed while the receipt opens.
    let left = x - y - (receiptWidth > 0 && arrival != nil ? (receiptWidth + 14) * reveal : 0)
    let width = layout.width - left
    let result = CGRect(x: 0, y: 0, width: width, height: Metrics.height)
    if capsule.bounds != result {
      capsule.bounds = result
      surface.frame = result
      capsule.shadowPath = CGPath(roundedRect: result, cornerWidth: y, cornerHeight: y, transform: nil)
    }
    capsule.position = CGPoint(x: bounds.midX + left / 2, y: BottomPanelPlacement.gap + y)
    capsule.transform = CATransform3DIdentity
    capsule.opacity = 1
    noticeDot.opacity = 0
    title.opacity = 0
    outgoingTitle.opacity = outgoingOpacity * oldIcon
    cancelButton.opacity = 0
    modeIcon.position = CGPoint(x: layout.titleX + Metrics.symbolWidth / 2 - 18 * fold, y: y)
    modeIcon.opacity = oldIcon * Float(layout.symbol)
    let iconScale = 1 - 0.65 * fold
    modeIcon.setAffineTransform(CGAffineTransform(scaleX: iconScale, y: iconScale))
    arrow.position = CGPoint(x: y, y: y)
    arrow.opacity = Float(ease((end - x - 10) / 13))
    if t <= 0.32 || arrow.path == nil || reduceMotion {
      drawArrow(fold: fold, shaft: shaft, tint: merge)
    }
    // Fill the departing symbol’s space from right to left without moving the last dot.
    let spread = reduceMotion ? 1 : ease((t - 0.06) / 0.24)
    let lastDot = layout.width - layout.titleX - Metrics.columnWidth / 2
    let expanded = (lastDot - y - 21) / CGFloat(columns.count - 1)
    let spacing = Metrics.step + (expanded - Metrics.step) * spread
    for (index, column) in columns.enumerated() {
      let px = lastDot - CGFloat(columns.count - 1 - index) * spacing
      let height = Metrics.columnWidth + meterState.levels[index] * 16 * (1 - merge)
      column.cornerRadius = Metrics.columnWidth / 2
      column.frame = CGRect(x: px - left - 1, y: y - height / 2, width: 2, height: height)
      let pulse = reduceMotion ? 0.5 : BottomPanelStyle.pulse(time: Double(t), offset: CGFloat(index))
      let live = min(1, 0.74 + meterState.levels[index] - 0.045 * abs(CGFloat(index - columns.count / 2)))
      column.opacity = Float(ease((px - x - 8) / 10) * (live * (1 - merge) + merge * (0.32 + 0.42 * pulse)))
    }
    finishButton.position = CGPoint(x: width - y, y: y)
    finishButton.opacity = 1
    let pop = reduceMotion ? 0 : pow(sin(.pi * min(1, max(0, elapsed / 0.24))), 2)
    let scale = 1 + 0.18 * pop
    finishButton.transform = CATransform3DMakeScale(scale, scale, 1)
    receipt.position = CGPoint(x: 10 + receiptWidth / 2, y: y)
    receipt.opacity = Float(ease((reveal - 0.56) / 0.44))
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
      let fade = min(1, max(0, live * CGFloat(columns.count / 2 + 1) - abs(offset)))
      let alpha = central ? live * opacity + (1 - live) * (0.38 + 0.62 * pulse) : opacity * fade
      column.opacity = Float(visibility * alpha)
      if column.opacity == 0 { continue }
      let diameter = Metrics.columnWidth + (central ? (1 - live) * (1.0 + 0.8 * pulse) : 0)
      let height = diameter + level * 16 * live
      let spacing = Metrics.step + max(0, 1 - live * 3) * 1.5
      column.cornerRadius = diameter / 2
      column.frame = CGRect(
        x: layout.meterX + offset * spacing - diameter / 2,
        y: (Metrics.height - height) / 2, width: diameter, height: height)
    }
  }

  private func control(at event: NSEvent) -> Control? {
    guard activeRunning, content?.kind == .listening || content?.kind == .fileCommand,
      cancelButton.opacity > 0.1 else { return nil }
    let point = convert(event.locationInWindow, from: nil)
    let local = surface.convert(point, from: layer)
    let radius = BottomPanelStyle.hitSize / 2
    guard abs(local.y - Metrics.height / 2) <= radius else { return nil }
    if abs(local.x - cancelButton.position.x) <= radius { return .cancel }
    if content?.kind == .listening, abs(local.x - finishButton.position.x) <= radius { return .finish }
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

  var fileHandoff: VoiceHandoff? {
    guard panel.isVisible, panel.contentView === bar, !showingNotice,
      !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return nil }
    return VoiceHandoff(window: panel, size: bar.visibleSize)
  }

  func choose(_ options: [(String, () -> Void)], on screen: NSScreen? = nil) {
    generation += 1
    bar.setActive(false)
    if screen != nil || placement == nil { placement = BottomPanelPlacement(screen: screen) }
    panel.ignoresMouseEvents = false
    panel.alphaValue = 1
    let width: CGFloat = 220
    let height = CGFloat(38 + options.count * 28)
    let frame = NSRect(x: 0, y: 0, width: width, height: height)
    let content = NSView(frame: frame)
    content.wantsLayer = true
    content.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    content.layer?.cornerRadius = 10
    let title = NSTextField(labelWithString: "选择要运行的技能")
    title.font = .systemFont(ofSize: 12, weight: .semibold)
    title.frame = NSRect(x: 12, y: height - 25, width: width - 24, height: 18)
    content.addSubview(title)
    for (i, option) in options.enumerated() {
      let button = ChoiceButton(frame: NSRect(
        x: 12, y: height - 54 - CGFloat(i * 28), width: width - 24, height: 24))
      button.controlSize = .small
      button.toolTip = option.0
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
    if !panel.isVisible { panel.orderFrontRegardless() }
  }

  func show(_ p: BarPhase, on screen: NSScreen? = nil) {
    generation += 1
    let listening = if case .listening = p { true } else { false }
    let fileCommand = if case .fileCommand = p { true } else { false }
    panel.ignoresMouseEvents = !listening && !fileCommand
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
    case .inserted: complete()
    case .pasteRequested: complete("已发送粘贴请求")
    case .unchanged: showNotice("原文未改动")
    case .unverifiedSkillPaste: showNotice("未确认写入，可在识别历史查看")
    case .unverifiedRewriteCopied, .copied: complete("已保留到剪贴板")
    case .partiallyPasted: showNotice("长稿未完整写入，可在识别历史查看")
    case .clipboardChanged: showNotice("剪贴板已更改，可在识别历史查看")
    case .copyFailed: showNotice("未能复制到剪贴板")
    }
  }

  private func complete(_ message: String? = nil) {
    if !panel.isVisible || panel.contentView !== bar { show(.thinking) }
    generation += 1
    let token = generation
    showingNotice = true
    panel.ignoresMouseEvents = true
    bar.complete(message: message) { [weak self] in
      guard let self, generation == token else { return }
      hide()
    }
    if let message { announce(message) }
  }

  private func announce(_ message: String) {
    NSAccessibility.post(
      element: panel, notification: .announcementRequested,
      userInfo: [
        .announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
      ])
  }

  func showNotice(_ message: String) {
    show(.notice(message))
    announce(message)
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
    panel.ignoresMouseEvents = true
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
