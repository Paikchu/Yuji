import AppKit
import QuartzCore

enum BarPhase {
  case listening(VoiceMode)
  case thinking
  case rewriting
  case notice(String)
}
final class VoiceBar: NSView {
  var cancel: () -> Void = {}
  var finish: () -> Void = {}
  private let pill = CALayer(), left = CAShapeLayer(), right = CAShapeLayer(),
    cross = CAShapeLayer(), check = CAShapeLayer()
  private let state = CATextLayer(), badge = CATextLayer()
  private var bars: [CALayer] = [], history = Array(repeating: CGFloat(0), count: 9)
  private var phase: BarPhase = .thinking
  private var lastSample = 0.0
  private var rx: CGFloat { bounds.midX }
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer!.addSublayer(pill)
    pill.backgroundColor = NSColor.black.cgColor
    pill.cornerRadius = 12
    pill.masksToBounds = true
    for shape in [left, right, cross, check] { pill.addSublayer(shape) }
    for _ in 0..<9 {
      let l = CALayer()
      l.backgroundColor = NSColor.white.cgColor
      l.cornerRadius = 1
      pill.addSublayer(l)
      bars.append(l)
    }
    for t in [state, badge] {
      t.contentsScale = 2
      t.alignmentMode = .center
      t.font = NSFont.systemFont(ofSize: 10, weight: .medium)
      t.fontSize = 10
      t.foregroundColor = NSColor.white.cgColor
    }
    pill.addSublayer(state)
    layer!.addSublayer(badge)
    badge.backgroundColor = NSColor(white: 0.10, alpha: 0.96).cgColor
    badge.cornerRadius = 6
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
  }
  required init?(coder: NSCoder) { nil }
  func configure(_ p: BarPhase, animate: Bool) {
    phase = p
    let listening: Bool
    let label: String
    let w: CGFloat
    switch p {
    case .listening(.rewrite):
      listening = true
      label = "正在录音改写，左侧取消，右侧完成"
      w = 79
    case .listening:
      listening = true
      label = "正在录音，左侧取消，右侧完成"
      w = 79
    case .thinking:
      listening = false
      label = "整理中"
      w = 70
    case .rewriting:
      listening = false
      label = "改写中"
      w = 70
    case .notice(let message):
      listening = false
      label = message
      let width = (message as NSString).size(withAttributes: [
        .font: NSFont.systemFont(ofSize: 11, weight: .medium)
      ]).width
      w = min(bounds.width - 4, ceil(width) + 24)
    }
    let h: CGFloat = 22.5
    let rect = CGRect(x: rx - w / 2, y: 2, width: w, height: h)
    let previous = pill.presentation()?.bounds.width ?? pill.bounds.width
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    pill.frame = rect
    left.path = CGPath(ellipseIn: CGRect(x: 4, y: 3, width: 16.5, height: 16.5), transform: nil)
    left.fillColor = NSColor(white: 0.22, alpha: 1).cgColor
    right.path = CGPath(
      ellipseIn: CGRect(x: w - 20.5, y: 3, width: 16.5, height: 16.5), transform: nil)
    right.fillColor = NSColor.white.cgColor
    func stroke(_ s: CAShapeLayer, _ points: [[CGPoint]], _ color: NSColor) {
      let path = CGMutablePath()
      for group in points {
        path.move(to: group[0])
        for v in group.dropFirst() { path.addLine(to: v) }
      }
      s.path = path
      s.strokeColor = color.cgColor
      s.fillColor = nil
      s.lineWidth = 1.4
      s.lineCap = .round
      s.lineJoin = .round
    }
    stroke(
      cross,
      [
        [CGPoint(x: 8.9, y: 7.9), CGPoint(x: 15.6, y: 14.6)],
        [CGPoint(x: 8.9, y: 14.6), CGPoint(x: 15.6, y: 7.9)],
      ], .white)
    stroke(
      check,
      [
        [CGPoint(x: w - 17.2, y: 11.6), CGPoint(x: w - 14.2, y: 8.6), CGPoint(x: w - 7.2, y: 15.4)]
      ],
      .black)
    for l in [left, right, cross, check] { l.isHidden = !listening }
    for (i, l) in bars.enumerated() {
      l.isHidden = !listening
      l.frame = CGRect(x: w / 2 + CGFloat(i - 4) * 3, y: 11, width: 2, height: 2)
    }
    state.frame = CGRect(x: 0, y: 5, width: w, height: 14)
    if case .notice = p { state.fontSize = 11 } else { state.fontSize = 10 }
    state.string = label
    state.isHidden = listening
    badge.isHidden = true
    if case .listening(let mode) = p, mode != .dictate {
      badge.string = mode == .rewrite ? "改写" : "自动翻译"
      badge.frame = CGRect(x: rx - 30, y: 31, width: 60, height: 18)
      badge.isHidden = false
    }
    setAccessibilityLabel(label)
    CATransaction.commit()
    if animate && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      let a = CABasicAnimation(keyPath: "bounds.size.width")
      a.fromValue = previous > 0 ? previous : 40
      a.toValue = w
      a.duration = 0.15
      a.timingFunction = CAMediaTimingFunction(name: .easeOut)
      pill.add(a, forKey: "width")
    }
    switch p {
    case .thinking, .rewriting:
      let pulse = CABasicAnimation(keyPath: "opacity")
      pulse.fromValue = 0.55
      pulse.toValue = 1
      pulse.duration = 0.65
      pulse.autoreverses = true
      pulse.repeatCount = .infinity
      state.add(pulse, forKey: "pulse")
    case .listening, .notice:
      state.removeAllAnimations()
    }
  }
  func meter(_ input: Float) {
    guard case .listening = phase else { return }
    if now() - lastSample > 0.043 {
      history.removeFirst()
      history.append(CGFloat(input))
      lastSample = now()
    }
    CATransaction.begin()
    CATransaction.setAnimationDuration(0.055)
    for (i, l) in bars.enumerated() {
      let h = 2 + history[i] * (3 + 9 * sin(CGFloat(i + 1) * CGFloat.pi / 10))
      l.bounds.size.height = h
      l.position.y = 11.25
    }
    CATransaction.commit()
  }
  override func mouseDown(with event: NSEvent) {
    guard case .listening = phase else { return }
    let p = convert(event.locationInWindow, from: nil)
    if p.y <= 28 && abs(p.x - rx) < 41 {
      if p.x < rx - 16 { cancel() } else if p.x > rx + 16 { finish() }
    }
  }
}
final class VoiceOverlay {
  let panel: NSPanel
  let bar: VoiceBar
  private var generation = 0
  init() {
    let frame = NSRect(x: 0, y: 0, width: 180, height: 56)
    panel = NSPanel(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    bar = VoiceBar(frame: frame)
    panel.contentView = bar
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.level = .statusBar
    panel.hidesOnDeactivate = false
    panel.isFloatingPanel = true
    panel.collectionBehavior = [
      .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle,
    ]
    panel.isReleasedWhenClosed = false
  }
  func show(_ p: BarPhase, on screen: NSScreen? = nil) {
    generation += 1
    if case .notice = p {
      panel.ignoresMouseEvents = true
    } else {
      panel.ignoresMouseEvents = false
    }
    if !panel.isVisible {
      let screen =
        screen ?? NSScreen.screens.first(where: {
          NSMouseInRect(NSEvent.mouseLocation, $0.frame, false)
        }) ?? NSScreen.main
      let frame = screen?.visibleFrame ?? .zero
      panel.setFrameOrigin(NSPoint(x: round(frame.midX - 90), y: frame.minY + 5))
      panel.alphaValue = 1
      panel.orderFrontRegardless()
    }
    panel.alphaValue = 1
    bar.configure(p, animate: true)
  }
  func finish(_ delivery: DraftDelivery) {
    switch delivery {
    case .inserted: hide()
    case .copied: showNotice("成稿已复制到剪贴板")
    case .copyFailed: showNotice("复制失败，可从菜单栏取回成稿")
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
    NSAnimationContext.runAnimationGroup { c in
      c.duration = 0.10
      panel.animator().alphaValue = 0
    } completionHandler: { [weak self] in
      guard let self, self.generation == token else { return }
      self.panel.orderOut(nil)
      self.panel.alphaValue = 1
    }
  }
}
