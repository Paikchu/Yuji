import AppKit
import QuartzCore

enum BarPhase {
  case listening(VoiceMode, prompt: String? = nil)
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

private struct RGBA {
  var r: CGFloat
  var g: CGFloat
  var b: CGFloat
  var a: CGFloat

  func lerp(to other: RGBA, t: CGFloat) -> RGBA {
    let k = max(0, min(1, t))
    return RGBA(
      r: r + (other.r - r) * k,
      g: g + (other.g - g) * k,
      b: b + (other.b - b) * k,
      a: a + (other.a - a) * k
    )
  }

  func withAlpha(_ alpha: CGFloat) -> RGBA {
    RGBA(r: r, g: g, b: b, a: alpha)
  }

  var cgColor: CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
  }
}

private struct ModePalette {
  var primary: RGBA
  var counter: RGBA
  var echo: RGBA
  var glow: RGBA

  func lerp(to other: ModePalette, t: CGFloat) -> ModePalette {
    ModePalette(
      primary: primary.lerp(to: other.primary, t: t),
      counter: counter.lerp(to: other.counter, t: t),
      echo: echo.lerp(to: other.echo, t: t),
      glow: glow.lerp(to: other.glow, t: t)
    )
  }

  // Warm paper ivory + celadon/pine jade for dictation
  static let dictate = ModePalette(
    primary: RGBA(r: 0.965, g: 0.949, b: 0.910, a: 1),
    counter: RGBA(r: 0.478, g: 0.788, b: 0.667, a: 1),
    echo: RGBA(r: 0.243, g: 0.545, b: 0.439, a: 1),
    glow: RGBA(r: 0.322, g: 0.659, b: 0.541, a: 1)
  )

  // Celadon ivory + sea-sky azure for translation (braiding two languages)
  static let translate = ModePalette(
    primary: RGBA(r: 0.902, g: 0.961, b: 0.933, a: 1),
    counter: RGBA(r: 0.455, g: 0.682, b: 0.969, a: 1),
    echo: RGBA(r: 0.294, g: 0.510, b: 0.831, a: 1),
    glow: RGBA(r: 0.392, g: 0.635, b: 0.925, a: 1)
  )

  // Warm parchment ivory + sunset amber-gold for rewrite & skills
  static let rewrite = ModePalette(
    primary: RGBA(r: 0.980, g: 0.953, b: 0.886, a: 1),
    counter: RGBA(r: 0.933, g: 0.722, b: 0.420, a: 1),
    echo: RGBA(r: 0.780, g: 0.525, b: 0.239, a: 1),
    glow: RGBA(r: 0.875, g: 0.647, b: 0.345, a: 1)
  )

  static func forMode(_ mode: VoiceMode) -> ModePalette {
    switch mode {
    case .dictate: return .dictate
    case .translate: return .translate
    case .rewrite: return .rewrite
    }
  }
}

private struct SpringValue {
  var value: CGFloat
  var velocity: CGFloat = 0
  var target: CGFloat

  init(_ initial: CGFloat) {
    self.value = initial
    self.target = initial
  }

  mutating func snap(_ v: CGFloat) {
    value = v
    target = v
    velocity = 0
  }

  mutating func step(dt: CGFloat, stiffness: CGFloat, damping: CGFloat) {
    let force = (target - value) * stiffness - velocity * damping
    velocity += force * dt
    value += velocity * dt
    if abs(target - value) < 0.0005 && abs(velocity) < 0.005 {
      value = target
      velocity = 0
    }
  }
}

private struct SyllablePearl {
  var progress: CGFloat
  var duration: CGFloat
  var strength: CGFloat
}

private final class DisplayLinkProxy: NSObject {
  weak var target: VoiceBar?
  init(_ target: VoiceBar) {
    self.target = target
  }
  @objc func tick(_ link: CADisplayLink) {
    target?.stepFrame(link)
  }
}

private final class AcousticCanvasLayer: CALayer {
  struct RenderState {
    var palette: ModePalette = .dictate
    var level: CGFloat = 0
    var low: CGFloat = 0
    var mid: CGFloat = 0
    var high: CGFloat = 0
    var aura: CGFloat = 0
    var phase1: CGFloat = 0
    var phase2: CGFloat = 0
    var phase3: CGFloat = 0
    var idleBreath: CGFloat = 0
    var loomPhase: CGFloat = 0
    var shimmerPhase: CGFloat = 0
    var listeningMix: CGFloat = 0
    var processingMix: CGFloat = 0
    var noticeMix: CGFloat = 0
    var statusLabel: String = ""
    var reduceMotion: Bool = false
    var history: [CGFloat] = Array(repeating: 0, count: 64)
    var historyHead: Int = 0
    var historyFrac: CGFloat = 0
    var pearls: [SyllablePearl] = []
  }

  var state = RenderState()

  // Pre-sampled Yuji intertwined twin curves from Support/AppIcon.svg (flipped for CG bottom-up y)
  private static let markTrackA: [CGPoint] = sampleMarkTrack(
    p0: CGPoint(x: 15, y: 100 - 54.8),
    c1: CGPoint(x: 12, y: 100 - 40.4),
    c2: CGPoint(x: 24, y: 100 - 28.4),
    p1: CGPoint(x: 39, y: 100 - 28.4),
    c3: CGPoint(x: 62, y: 100 - 28.4),
    c4: CGPoint(x: 59, y: 100 - 56.4),
    p2: CGPoint(x: 80, y: 100 - 56.4)
  )

  private static let markTrackB: [CGPoint] = sampleMarkTrack(
    p0: CGPoint(x: 85, y: 100 - 45.2),
    c1: CGPoint(x: 88, y: 100 - 59.6),
    c2: CGPoint(x: 76, y: 100 - 71.6),
    p1: CGPoint(x: 61, y: 100 - 71.6),
    c3: CGPoint(x: 38, y: 100 - 71.6),
    c4: CGPoint(x: 41, y: 100 - 43.6),
    p2: CGPoint(x: 20, y: 100 - 43.6)
  )

  private static func sampleMarkTrack(
    p0: CGPoint, c1: CGPoint, c2: CGPoint, p1: CGPoint,
    c3: CGPoint, c4: CGPoint, p2: CGPoint
  ) -> [CGPoint] {
    func cubic(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint, t: CGFloat) -> CGPoint {
      let mt = 1 - t
      let mt2 = mt * mt
      let t2 = t * t
      let w0 = mt2 * mt
      let w1 = 3 * mt2 * t
      let w2 = 3 * mt * t2
      let w3 = t2 * t
      return CGPoint(
        x: w0 * a.x + w1 * b.x + w2 * c.x + w3 * d.x,
        y: w0 * a.y + w1 * b.y + w2 * c.y + w3 * d.y
      )
    }
    var pts: [CGPoint] = []
    let segSteps = 32
    for i in 0..<segSteps {
      pts.append(cubic(p0, c1, c2, p1, t: CGFloat(i) / CGFloat(segSteps)))
    }
    for i in 0...segSteps {
      pts.append(cubic(p1, c3, c4, p2, t: CGFloat(i) / CGFloat(segSteps)))
    }
    return pts
  }

  override func draw(in ctx: CGContext) {
    let w = bounds.width
    let h = bounds.height
    guard w > 4, h > 4 else { return }

    ctx.saveGState()
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    if state.listeningMix > 0.005 {
      drawListeningRibbons(in: ctx, width: w, height: h, alpha: state.listeningMix)
    }
    if state.processingMix > 0.005 {
      drawProcessingLoom(in: ctx, height: h, alpha: state.processingMix)
      drawStatusText(
        in: ctx, rect: CGRect(x: 27, y: 0, width: max(12, w - 37), height: h),
        alpha: state.processingMix, shimmer: !state.reduceMotion
      )
    }
    if state.noticeMix > 0.005 {
      drawNoticeDot(in: ctx, height: h, alpha: state.noticeMix)
      drawStatusText(
        in: ctx, rect: CGRect(x: 22, y: 0, width: max(12, w - 34), height: h),
        alpha: state.noticeMix, shimmer: false
      )
    }

    ctx.restoreGState()
  }

  private func sampleHistory(at u: CGFloat) -> CGFloat {
    let count = state.history.count
    guard count > 1 else { return 0 }
    // Older samples reside further left; newest at right-center or swept across smoothly
    let span = CGFloat(count - 18)
    let age = (1 - u) * span + state.historyFrac
    let i0 = Int(floor(age))
    let frac = age - CGFloat(i0)
    let smooth = frac * frac * (3 - 2 * frac)
    let idx0 = ((state.historyHead - 1 - i0) % count + count) % count
    let idx1 = ((state.historyHead - 1 - (i0 + 1)) % count + count) % count
    return state.history[idx0] * (1 - smooth) + state.history[idx1] * smooth
  }

  private func drawListeningRibbons(in ctx: CGContext, width w: CGFloat, height h: CGFloat, alpha: CGFloat) {
    let leftX: CGFloat = 25.0
    let rightX: CGFloat = max(leftX + 12, w - 25.0)
    let spanX = rightX - leftX
    let midY = h * 0.5
    let maxAmp: CGFloat = (h * 0.5) - 3.6

    ctx.saveGState()
    ctx.setAlpha(alpha)

    // 1. Soft internal chamber radial glow behind the acoustic weave
    let glowAlpha = (0.08 + 0.22 * state.aura) * alpha
    if let space = CGColorSpace(name: CGColorSpace.sRGB),
      let grad = CGGradient(
        colorsSpace: space,
        colors: [
          state.palette.glow.withAlpha(glowAlpha).cgColor,
          state.palette.glow.withAlpha(0).cgColor,
        ] as CFArray,
        locations: [0, 1]
      )
    {
      ctx.saveGState()
      ctx.setBlendMode(.plusLighter)
      let center = CGPoint(x: (leftX + rightX) * 0.5, y: midY)
      ctx.drawRadialGradient(
        grad, startCenter: center, startRadius: 1,
        endCenter: center, endRadius: spanX * 0.58,
        options: []
      )
      ctx.restoreGState()
    }

    // 2. Tiny precision anchor tie-points at left and right ends
    let anchorColor = state.palette.primary.withAlpha(0.38)
    ctx.setFillColor(anchorColor.cgColor)
    ctx.fillEllipse(in: CGRect(x: leftX - 0.75, y: midY - 0.75, width: 1.5, height: 1.5))
    ctx.fillEllipse(in: CGRect(x: rightX - 0.75, y: midY - 0.75, width: 1.5, height: 1.5))

    let steps = 48
    let p1 = state.reduceMotion ? 0.45 : state.phase1
    let p2 = state.reduceMotion ? 1.15 : state.phase2
    let p3 = state.reduceMotion ? 0.0 : state.phase3
    let breath = state.reduceMotion ? 0.5 : sin(state.idleBreath)

    func envelope(_ u: CGFloat) -> CGFloat {
      pow(max(0, sin(.pi * u)), 1.18)
    }

    func softLimit(_ v: CGFloat) -> CGFloat {
      maxAmp * CGFloat(tanh(Double(v / maxAmp)))
    }

    // Compute wave points
    var primaryPts = [CGPoint](repeating: .zero, count: steps + 1)
    var counterPts = [CGPoint](repeating: .zero, count: steps + 1)
    var echoPts = [CGPoint](repeating: .zero, count: steps + 1)
    var sibilancePts = [CGPoint](repeating: .zero, count: steps + 1)

    for i in 0...steps {
      let u = CGFloat(i) / CGFloat(steps)
      let x = leftX + spanX * u
      let env = envelope(u)
      let hist = state.reduceMotion ? state.level : sampleHistory(at: u)
      let energy = max(state.level * 0.42, hist)

      // Idle signature: serene anti-symmetric Yuji S-weave gently breathing
      let idleWaveA = (1.35 + 0.45 * breath) * sin(2 * .pi * u - p1 * 0.35)
      let idleWaveB = -(1.35 + 0.45 * breath) * sin(2 * .pi * u + p2 * 0.35)

      let voiceGain = energy * (0.65 + 0.55 * state.low)
      let activeA =
        (sin(2 * .pi * 1.35 * u - p1) * 0.72 + sin(2 * .pi * 2.45 * u + p1 * 0.62) * 0.34)
        * (7.6 * voiceGain)

      let midGain = max(state.level * 0.35, state.mid) * 0.65 + hist * 0.45
      let activeB =
        (-sin(2 * .pi * 1.65 * u + p2) * 0.70 + cos(2 * .pi * 2.85 * u - p2 * 0.68) * 0.36)
        * (7.2 * midGain)

      let activeEcho =
        (sin(2 * .pi * 1.15 * u - p1 * 0.78 + 0.95) * 0.78 + cos(2 * .pi * 2.0 * u + p2 * 0.4) * 0.25)
        * (6.5 * (state.level * 0.6 + hist * 0.4))

      let fade = max(0, 1 - state.level * 2.4)
      let yA = midY + softLimit(env * (idleWaveA * fade + activeA))
      let yB = midY + softLimit(env * (idleWaveB * fade + activeB))
      let yE = midY + softLimit(env * (idleWaveA * 0.55 * fade + activeEcho))

      primaryPts[i] = CGPoint(x: x, y: yA)
      counterPts[i] = CGPoint(x: x, y: yB)
      echoPts[i] = CGPoint(x: x, y: yE)

      let highAmp = max(0, state.high - 0.10) * 5.2
      let yS = midY + softLimit(env * (sin(2 * .pi * 4.2 * u - p3) * highAmp + activeA * 0.35))
      sibilancePts[i] = CGPoint(x: x, y: yS)
    }

    // 3. Deep echo ribbon
    drawTaperedRibbon(
      in: ctx, points: echoPts,
      baseHalfWidth: 0.72 + 0.28 * state.low,
      color: state.palette.echo,
      coreAlpha: 0.44 + 0.18 * state.level,
      bloomWidth: 2.0,
      bloomAlpha: 0.10 * state.aura,
      additiveBody: false,
      drawSpecularSpine: false
    )

    // 4. Counter-phase mode ribbon (Celadon / Sky-Azure / Sunset Amber)
    drawTaperedRibbon(
      in: ctx, points: counterPts,
      baseHalfWidth: 0.78 + 0.36 * state.mid,
      color: state.palette.counter,
      coreAlpha: 0.86 + 0.12 * state.mid,
      bloomWidth: 2.5,
      bloomAlpha: 0.14 + 0.18 * state.mid,
      additiveBody: true,
      drawSpecularSpine: false
    )

    // 5. High-frequency sibilance filament when crisp consonants arrive
    if state.high > 0.12 && !state.reduceMotion {
      let sibAlpha = min(0.75, (state.high - 0.12) * 1.35)
      ctx.saveGState()
      ctx.setBlendMode(.plusLighter)
      let sibPath = smoothOpenPath(for: sibilancePts)
      ctx.addPath(sibPath)
      ctx.setStrokeColor(state.palette.counter.lerp(to: state.palette.primary, t: 0.6).withAlpha(sibAlpha).cgColor)
      ctx.setLineWidth(0.55)
      ctx.setLineCap(.round)
      ctx.strokePath()
      ctx.restoreGState()
    }

    // 6. Primary hero ribbon (Warm Paper Ivory)
    drawTaperedRibbon(
      in: ctx, points: primaryPts,
      baseHalfWidth: 0.85 + 0.38 * state.level,
      color: state.palette.primary,
      coreAlpha: 0.90,
      bloomWidth: 2.8,
      bloomAlpha: 0.13 + 0.20 * state.level,
      additiveBody: true,
      drawSpecularSpine: true
    )

    // 7. Syllable Glide Pearls riding along the hero ribbon
    if !state.reduceMotion && !state.pearls.isEmpty {
      ctx.saveGState()
      ctx.setBlendMode(.plusLighter)
      for pearl in state.pearls {
        let t = max(0, min(1, pearl.progress / pearl.duration))
        let eased = 1 - pow(1 - t, 2.2)
        let u = 0.06 + 0.88 * eased
        let fIdx = u * CGFloat(steps)
        let i0 = min(steps - 1, max(0, Int(floor(fIdx))))
        let frac = fIdx - CGFloat(i0)
        let pt = CGPoint(
          x: primaryPts[i0].x * (1 - frac) + primaryPts[i0 + 1].x * frac,
          y: primaryPts[i0].y * (1 - frac) + primaryPts[i0 + 1].y * frac
        )
        let fade = sin(.pi * t)
        let pearlAlpha = fade * (0.65 + 0.35 * pearl.strength)
        let r: CGFloat = 1.05 + 0.32 * pearl.strength

        // Soft halo
        if let space = CGColorSpace(name: CGColorSpace.sRGB),
          let grad = CGGradient(
            colorsSpace: space,
            colors: [
              state.palette.primary.withAlpha(0.55 * pearlAlpha).cgColor,
              state.palette.counter.withAlpha(0.18 * pearlAlpha).cgColor,
              state.palette.counter.withAlpha(0).cgColor,
            ] as CFArray,
            locations: [0, 0.45, 1]
          )
        {
          ctx.drawRadialGradient(
            grad, startCenter: pt, startRadius: 0,
            endCenter: pt, endRadius: 4.0, options: []
          )
        }
        ctx.setFillColor(state.palette.primary.withAlpha(pearlAlpha).cgColor)
        ctx.fillEllipse(in: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
      }
      ctx.restoreGState()
    }

    ctx.restoreGState()
  }

  private func smoothOpenPath(for pts: [CGPoint]) -> CGPath {
    let path = CGMutablePath()
    guard pts.count >= 2 else { return path }
    path.move(to: pts[0])
    for i in 1..<(pts.count - 1) {
      let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) * 0.5, y: (pts[i].y + pts[i + 1].y) * 0.5)
      path.addQuadCurve(to: mid, control: pts[i])
    }
    path.addLine(to: pts[pts.count - 1])
    return path
  }

  private func drawTaperedRibbon(
    in ctx: CGContext,
    points: [CGPoint],
    baseHalfWidth: CGFloat,
    color: RGBA,
    coreAlpha: CGFloat,
    bloomWidth: CGFloat,
    bloomAlpha: CGFloat,
    additiveBody: Bool,
    drawSpecularSpine: Bool
  ) {
    let n = points.count
    guard n >= 3 else { return }

    // Pass 1: optical bloom under-stroke
    let centerPath = smoothOpenPath(for: points)
    if bloomAlpha > 0.01 {
      ctx.saveGState()
      ctx.setBlendMode(.plusLighter)
      ctx.addPath(centerPath)
      ctx.setStrokeColor(color.withAlpha(bloomAlpha).cgColor)
      ctx.setLineWidth(bloomWidth)
      ctx.setLineCap(.round)
      ctx.setLineJoin(.round)
      ctx.strokePath()
      ctx.restoreGState()
    }

    // Build upper and lower calligraphic contour
    var upper = [CGPoint](repeating: .zero, count: n)
    var lower = [CGPoint](repeating: .zero, count: n)
    let midY = points[0].y

    for i in 0..<n {
      let pPrev = points[max(0, i - 1)]
      let pNext = points[min(n - 1, i + 1)]
      let dx = pNext.x - pPrev.x
      let dy = pNext.y - pPrev.y
      let len = max(0.001, hypot(dx, dy))
      let nx = -dy / len
      let ny = dx / len

      let u = CGFloat(i) / CGFloat(n - 1)
      let taper = pow(max(0, sin(.pi * u)), 0.72)
      let disp = abs(points[i].y - midY)
      let crest = min(0.45, disp * 0.055)
      let hw = max(0.20, baseHalfWidth * taper * (0.76 + crest))

      upper[i] = CGPoint(x: points[i].x + nx * hw, y: points[i].y + ny * hw)
      lower[i] = CGPoint(x: points[i].x - nx * hw, y: points[i].y - ny * hw)
    }

    let body = CGMutablePath()
    body.move(to: upper[0])
    for i in 1..<(n - 1) {
      let mid = CGPoint(x: (upper[i].x + upper[i + 1].x) * 0.5, y: (upper[i].y + upper[i + 1].y) * 0.5)
      body.addQuadCurve(to: mid, control: upper[i])
    }
    body.addLine(to: upper[n - 1])
    body.addLine(to: lower[n - 1])
    for i in stride(from: n - 2, through: 1, by: -1) {
      let mid = CGPoint(x: (lower[i].x + lower[i - 1].x) * 0.5, y: (lower[i].y + lower[i - 1].y) * 0.5)
      body.addQuadCurve(to: mid, control: lower[i])
    }
    body.addLine(to: lower[0])
    body.closeSubpath()

    // Pass 2: tapered silk gradient fill
    ctx.saveGState()
    if additiveBody { ctx.setBlendMode(.plusLighter) }
    ctx.addPath(body)
    ctx.clip()
    if let space = CGColorSpace(name: CGColorSpace.sRGB),
      let grad = CGGradient(
        colorsSpace: space,
        colors: [
          color.withAlpha(coreAlpha * 0.28).cgColor,
          color.withAlpha(coreAlpha).cgColor,
          color.withAlpha(coreAlpha * 0.28).cgColor,
        ] as CFArray,
        locations: [0, 0.5, 1]
      )
    {
      ctx.drawLinearGradient(
        grad,
        start: CGPoint(x: points[0].x, y: 0),
        end: CGPoint(x: points[n - 1].x, y: 0),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
      )
    }
    ctx.restoreGState()

    // Pass 3: subtle specular core spine
    if drawSpecularSpine {
      ctx.saveGState()
      ctx.setBlendMode(.plusLighter)
      ctx.addPath(centerPath)
      ctx.setStrokeColor(RGBA(r: 1, g: 0.99, b: 0.96, a: 0.28 + 0.36 * state.level).cgColor)
      ctx.setLineWidth(0.58)
      ctx.setLineCap(.round)
      ctx.strokePath()
      ctx.restoreGState()
    }
  }

  private func drawProcessingLoom(in ctx: CGContext, height h: CGFloat, alpha: CGFloat) {
    let size: CGFloat = 15
    let originX: CGFloat = 9
    let originY: CGFloat = (h - size) * 0.5
    let scale = size / 100.0

    func mapped(_ track: [CGPoint]) -> [CGPoint] {
      track.map { CGPoint(x: originX + $0.x * scale, y: originY + $0.y * scale) }
    }

    let ptsA = mapped(Self.markTrackA)
    let ptsB = mapped(Self.markTrackB)

    ctx.saveGState()
    ctx.setAlpha(alpha)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    // Ghost tracks
    let pathA = smoothOpenPath(for: ptsA)
    let pathB = smoothOpenPath(for: ptsB)

    ctx.addPath(pathA)
    ctx.setStrokeColor(state.palette.primary.withAlpha(0.24).cgColor)
    ctx.setLineWidth(1.55)
    ctx.strokePath()

    ctx.addPath(pathB)
    ctx.setStrokeColor(state.palette.counter.withAlpha(0.26).cgColor)
    ctx.setLineWidth(1.55)
    ctx.strokePath()

    if state.reduceMotion {
      let pulse = 0.65 + 0.30 * sin(state.idleBreath)
      ctx.addPath(pathA)
      ctx.setStrokeColor(state.palette.primary.withAlpha(pulse).cgColor)
      ctx.setLineWidth(1.75)
      ctx.strokePath()

      ctx.addPath(pathB)
      ctx.setStrokeColor(state.palette.counter.withAlpha(pulse * 0.9).cgColor)
      ctx.setLineWidth(1.75)
      ctx.strokePath()
      ctx.restoreGState()
      return
    }

    // Two luminous comet arcs gliding smoothly along the twin curves
    func drawComet(pts: [CGPoint], headNorm: CGFloat, color: RGBA) {
      let count = pts.count
      guard count > 4 else { return }
      let tailSpan: CGFloat = 0.42
      let slices = 14
      ctx.saveGState()
      ctx.setBlendMode(.plusLighter)

      for s in 0..<slices {
        let f0 = CGFloat(s) / CGFloat(slices)
        let f1 = CGFloat(s + 1) / CGFloat(slices)
        let t0 = headNorm - (1 - f0) * tailSpan
        let t1 = headNorm - (1 - f1) * tailSpan
        if t1 < 0 || t0 > 1 { continue }
        let ct0 = max(0, min(1, t0))
        let ct1 = max(0, min(1, t1))
        guard ct1 > ct0 else { continue }

        let idx0 = min(count - 2, max(0, Int(floor(ct0 * CGFloat(count - 1)))))
        let idx1 = min(count - 1, max(idx0 + 1, Int(ceil(ct1 * CGFloat(count - 1)))))

        let seg = CGMutablePath()
        seg.move(to: pts[idx0])
        for k in (idx0 + 1)...idx1 { seg.addLine(to: pts[k]) }

        let intensity = pow((f0 + f1) * 0.5, 1.55)
        let edgeFade = min(1, min(ct1 * 4.5, (1 - ct0) * 4.5))
        ctx.addPath(seg)
        ctx.setStrokeColor(color.withAlpha(0.95 * intensity * edgeFade).cgColor)
        ctx.setLineWidth(1.0 + 1.0 * intensity)
        ctx.strokePath()
      }

      if headNorm >= 0 && headNorm <= 1 {
        let fIdx = headNorm * CGFloat(count - 1)
        let i0 = min(count - 2, max(0, Int(floor(fIdx))))
        let frac = fIdx - CGFloat(i0)
        let head = CGPoint(
          x: pts[i0].x * (1 - frac) + pts[i0 + 1].x * frac,
          y: pts[i0].y * (1 - frac) + pts[i0 + 1].y * frac
        )
        let edgeFade = min(1, min(headNorm * 6, (1 - headNorm) * 6))
        ctx.setFillColor(RGBA(r: 1, g: 0.99, b: 0.96, a: 0.92 * edgeFade).cgColor)
        ctx.fillEllipse(in: CGRect(x: head.x - 1.05, y: head.y - 1.05, width: 2.1, height: 2.1))
      }
      ctx.restoreGState()
    }

    let headA = state.loomPhase.truncatingRemainder(dividingBy: 1.4) - 0.1
    let headB = (state.loomPhase + 0.7).truncatingRemainder(dividingBy: 1.4) - 0.1
    drawComet(pts: ptsA, headNorm: headA, color: state.palette.primary)
    drawComet(pts: ptsB, headNorm: headB, color: state.palette.counter)

    ctx.restoreGState()
  }

  private func drawNoticeDot(in ctx: CGContext, height h: CGFloat, alpha: CGFloat) {
    let center = CGPoint(x: 13, y: h * 0.5)
    let dotColor = RGBA(r: 0.478, g: 0.788, b: 0.667, a: 1)

    ctx.saveGState()
    ctx.setAlpha(alpha)
    if let space = CGColorSpace(name: CGColorSpace.sRGB),
      let grad = CGGradient(
        colorsSpace: space,
        colors: [
          dotColor.withAlpha(0.55).cgColor,
          dotColor.withAlpha(0).cgColor,
        ] as CFArray,
        locations: [0, 1]
      )
    {
      ctx.setBlendMode(.plusLighter)
      ctx.drawRadialGradient(
        grad, startCenter: center, startRadius: 0,
        endCenter: center, endRadius: 5.2, options: []
      )
    }
    ctx.setBlendMode(.normal)
    ctx.setFillColor(dotColor.cgColor)
    ctx.fillEllipse(in: CGRect(x: center.x - 2.3, y: center.y - 2.3, width: 4.6, height: 4.6))
    ctx.restoreGState()
  }

  private func drawStatusText(in ctx: CGContext, rect: CGRect, alpha: CGFloat, shimmer: Bool) {
    guard !state.statusLabel.isEmpty, rect.width > 12 else { return }
    let font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
    let para = NSMutableParagraphStyle()
    para.alignment = .center
    para.lineBreakMode = .byTruncatingTail
    let attrs: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: NSColor(srgbRed: 0.965, green: 0.949, blue: 0.910, alpha: 0.94),
      .paragraphStyle: para,
    ]
    let str = NSAttributedString(string: state.statusLabel, attributes: attrs)
    let measured = str.boundingRect(
      with: NSSize(width: rect.width, height: rect.height),
      options: [.usesLineFragmentOrigin, .usesFontLeading]
    )
    let drawRect = CGRect(
      x: rect.minX,
      y: rect.midY - ceil(measured.height) * 0.5,
      width: rect.width,
      height: ceil(measured.height)
    )

    ctx.saveGState()
    ctx.setAlpha(alpha)
    if shimmer {
      ctx.beginTransparencyLayer(in: rect, auxiliaryInfo: nil)
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
      str.draw(in: drawRect)
      NSGraphicsContext.restoreGraphicsState()

      ctx.setBlendMode(.sourceIn)
      let p = max(0, min(1, state.shimmerPhase))
      let center = rect.minX + rect.width * (p * 1.6 - 0.3)
      let band = max(18, rect.width * 0.36)
      if let space = CGColorSpace(name: CGColorSpace.sRGB),
        let grad = CGGradient(
          colorsSpace: space,
          colors: [
            RGBA(r: 0.95, g: 0.93, b: 0.89, a: 0.72).cgColor,
            RGBA(r: 1.00, g: 0.99, b: 0.97, a: 1.00).cgColor,
            RGBA(r: 0.95, g: 0.93, b: 0.89, a: 0.72).cgColor,
          ] as CFArray,
          locations: [0, 0.5, 1]
        )
      {
        ctx.drawLinearGradient(
          grad,
          start: CGPoint(x: center - band, y: rect.midY),
          end: CGPoint(x: center + band, y: rect.midY),
          options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
      }
      ctx.endTransparencyLayer()
    } else {
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
      str.draw(in: drawRect)
      NSGraphicsContext.restoreGraphicsState()
    }
    ctx.restoreGState()
  }
}

final class VoiceBar: NSView {
  var cancel: () -> Void = {}
  var finish: () -> Void = {}
  var sampleProvider: (() -> VoiceSample)?
  var onFrame: ((Double) -> Void)?

  private let pillContainer = CALayer()
  private let glowLayer = CALayer()
  private let pillClip = CALayer()
  private let pillBg = CAGradientLayer()
  private let pillRimMask = CAShapeLayer()
  private let pillRim = CAGradientLayer()
  private let canvasLayer = AcousticCanvasLayer()

  private let leftBtn = CALayer()
  private let rightBtn = CALayer()
  private let crossLayer = CAShapeLayer()
  private let checkLayer = CAShapeLayer()

  private let badgeContainer = CALayer()
  private let badgeBg = CAGradientLayer()
  private let badgeRimMask = CAShapeLayer()
  private let badgeRim = CAGradientLayer()
  private let badgeDot = CALayer()
  private let badgeText = CATextLayer()

  private var phase: BarPhase = .thinking
  private var isListening = false
  private var isNotice = false
  private var hasBadge = false
  private var targetVoiceMode: VoiceMode = .dictate
  private var targetPalette: ModePalette = .dictate
  private var currentPalette: ModePalette = .dictate

  private var targetSample: VoiceSample = .silent
  private var sLevel: CGFloat = 0
  private var prevSLevel: CGFloat = 0
  private var sLow: CGFloat = 0
  private var sMid: CGFloat = 0
  private var sHigh: CGFloat = 0
  private var sAura: CGFloat = 0

  private var phase1: CGFloat = 0
  private var phase2: CGFloat = 0
  private var phase3: CGFloat = 0
  private var idleBreath: CGFloat = 0
  private var loomPhase: CGFloat = 0
  private var shimmerPhase: CGFloat = 0

  private var history = Array(repeating: CGFloat(0), count: 64)
  private var historyHead = 0
  private var historyFrac: CGFloat = 0
  private var pearls: [SyllablePearl] = []
  private var lastPearlTime: Double = 0

  private var pillWidth = SpringValue(102)
  private var pillHeight = SpringValue(26)
  private var appearProgress = SpringValue(1)
  private var listeningMix = SpringValue(0)
  private var processingMix = SpringValue(0)
  private var noticeMix = SpringValue(0)
  private var badgeProgress = SpringValue(0)
  private var leftHover = SpringValue(0)
  private var rightHover = SpringValue(0)
  private var leftPress = SpringValue(0)
  private var rightPress = SpringValue(0)

  private var trackingArea: NSTrackingArea?
  private var hoveredControl: Int = 0 // 0 none, 1 left, 2 right
  private var pressedControl: Int = 0
  private var displayLink: CADisplayLink?
  private var linkProxy: DisplayLinkProxy?
  private var lastTickTime: Double = 0
  private var activeRunning = false
  private var lastBadgeWidth: CGFloat = 68
  private var currentStatusLabel: String = ""

  private var rx: CGFloat { bounds.midX }
  private let pillBottomY: CGFloat = 18

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    setupLayers()
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
  }

  required init?(coder: NSCoder) { nil }

  deinit {
    stopDisplayLink()
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea { removeTrackingArea(trackingArea) }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingArea = area
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    updateBackingScale()
    if activeRunning { startDisplayLink(forceRecreate: true) }
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    updateBackingScale()
  }

  private func updateBackingScale() {
    let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    canvasLayer.contentsScale = scale
    badgeText.contentsScale = scale
    crossLayer.contentsScale = scale
    checkLayer.contentsScale = scale
    pillRimMask.contentsScale = scale
    badgeRimMask.contentsScale = scale
  }

  private func setupLayers() {
    guard let root = layer else { return }

    // Outer ambient glow behind pill
    glowLayer.cornerRadius = 15
    glowLayer.shadowOpacity = 0.35
    glowLayer.shadowOffset = .zero
    glowLayer.shadowRadius = 10
    pillContainer.addSublayer(glowLayer)

    // Elevation shadow on pillContainer
    pillContainer.shadowColor = NSColor.black.cgColor
    pillContainer.shadowOpacity = 0.38
    pillContainer.shadowRadius = 11
    pillContainer.shadowOffset = CGSize(width: 0, height: -3)
    root.addSublayer(pillContainer)

    // Clipped capsule interior
    pillClip.cornerRadius = 13
    pillClip.cornerCurve = .continuous
    pillClip.masksToBounds = true
    pillContainer.addSublayer(pillClip)

    // Obsidian-pine gradient background
    pillBg.colors = [
      RGBA(r: 0.106, g: 0.137, b: 0.122, a: 0.95).cgColor,
      RGBA(r: 0.059, g: 0.078, b: 0.071, a: 0.96).cgColor,
    ]
    pillBg.startPoint = CGPoint(x: 0.5, y: 1)
    pillBg.endPoint = CGPoint(x: 0.5, y: 0)
    pillClip.addSublayer(pillBg)

    // Acoustic canvas
    canvasLayer.needsDisplayOnBoundsChange = true
    pillClip.addSublayer(canvasLayer)

    // Left (cancel) button
    leftBtn.cornerRadius = 9
    leftBtn.cornerCurve = .continuous
    leftBtn.backgroundColor = RGBA(r: 0.957, g: 0.937, b: 0.890, a: 0.09).cgColor
    pillClip.addSublayer(leftBtn)

    crossLayer.fillColor = nil
    crossLayer.strokeColor = RGBA(r: 0.965, g: 0.949, b: 0.910, a: 0.92).cgColor
    crossLayer.lineWidth = 1.3
    crossLayer.lineCap = .round
    crossLayer.lineJoin = .round
    let crossPath = CGMutablePath()
    crossPath.move(to: CGPoint(x: 6.0, y: 6.0))
    crossPath.addLine(to: CGPoint(x: 12.0, y: 12.0))
    crossPath.move(to: CGPoint(x: 6.0, y: 12.0))
    crossPath.addLine(to: CGPoint(x: 12.0, y: 6.0))
    crossLayer.path = crossPath
    leftBtn.addSublayer(crossLayer)

    // Right (finish) button
    rightBtn.cornerRadius = 9
    rightBtn.cornerCurve = .continuous
    rightBtn.backgroundColor = RGBA(r: 0.953, g: 0.933, b: 0.886, a: 1).cgColor
    pillClip.addSublayer(rightBtn)

    checkLayer.fillColor = nil
    checkLayer.strokeColor = RGBA(r: 0.078, g: 0.106, b: 0.094, a: 1).cgColor
    checkLayer.lineWidth = 1.45
    checkLayer.lineCap = .round
    checkLayer.lineJoin = .round
    let checkPath = CGMutablePath()
    checkPath.move(to: CGPoint(x: 5.0, y: 9.2))
    checkPath.addLine(to: CGPoint(x: 7.9, y: 6.3))
    checkPath.addLine(to: CGPoint(x: 13.2, y: 11.7))
    checkLayer.path = checkPath
    rightBtn.addSublayer(checkLayer)

    // Specular hairline rim around pill
    pillRimMask.fillColor = nil
    pillRimMask.strokeColor = NSColor.white.cgColor
    pillRimMask.lineWidth = 0.85
    pillRim.colors = [
      RGBA(r: 0.97, g: 0.95, b: 0.91, a: 0.24).cgColor,
      RGBA(r: 0.97, g: 0.95, b: 0.91, a: 0.05).cgColor,
    ]
    pillRim.startPoint = CGPoint(x: 0.5, y: 1)
    pillRim.endPoint = CGPoint(x: 0.5, y: 0)
    pillRim.mask = pillRimMask
    pillClip.addSublayer(pillRim)

    // Floating mode badge above pill
    badgeContainer.cornerRadius = 9
    badgeContainer.cornerCurve = .continuous
    badgeContainer.shadowColor = NSColor.black.cgColor
    badgeContainer.shadowOpacity = 0.28
    badgeContainer.shadowRadius = 7
    badgeContainer.shadowOffset = CGSize(width: 0, height: -2)
    badgeContainer.isHidden = true
    root.addSublayer(badgeContainer)

    badgeBg.cornerRadius = 9
    badgeBg.cornerCurve = .continuous
    badgeBg.masksToBounds = true
    badgeBg.colors = [
      RGBA(r: 0.114, g: 0.145, b: 0.129, a: 0.95).cgColor,
      RGBA(r: 0.071, g: 0.094, b: 0.082, a: 0.96).cgColor,
    ]
    badgeBg.startPoint = CGPoint(x: 0.5, y: 1)
    badgeBg.endPoint = CGPoint(x: 0.5, y: 0)
    badgeContainer.addSublayer(badgeBg)

    badgeDot.cornerRadius = 2.2
    badgeContainer.addSublayer(badgeDot)

    badgeText.font = NSFont.systemFont(ofSize: 10, weight: .medium)
    badgeText.fontSize = 10
    badgeText.alignmentMode = .left
    badgeText.truncationMode = .end
    badgeText.foregroundColor = RGBA(r: 0.965, g: 0.949, b: 0.910, a: 0.95).cgColor
    badgeContainer.addSublayer(badgeText)

    badgeRimMask.fillColor = nil
    badgeRimMask.strokeColor = NSColor.white.cgColor
    badgeRimMask.lineWidth = 0.75
    badgeRim.colors = [
      RGBA(r: 0.97, g: 0.95, b: 0.91, a: 0.22).cgColor,
      RGBA(r: 0.97, g: 0.95, b: 0.91, a: 0.05).cgColor,
    ]
    badgeRim.startPoint = CGPoint(x: 0.5, y: 1)
    badgeRim.endPoint = CGPoint(x: 0.5, y: 0)
    badgeRim.mask = badgeRimMask
    badgeRim.cornerRadius = 9
    badgeContainer.addSublayer(badgeRim)

    updateBackingScale()
  }

  func setActive(_ active: Bool) {
    activeRunning = active
    if active {
      startDisplayLink(forceRecreate: false)
    } else {
      stopDisplayLink()
      hoveredControl = 0
      pressedControl = 0
      leftHover.snap(0)
      rightHover.snap(0)
      leftPress.snap(0)
      rightPress.snap(0)
    }
  }

  private func startDisplayLink(forceRecreate: Bool) {
    if forceRecreate { stopDisplayLink() }
    guard displayLink == nil else { return }
    let proxy = DisplayLinkProxy(self)
    self.linkProxy = proxy
    let link = self.displayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    link.add(to: .main, forMode: .common)
    displayLink = link
    lastTickTime = 0
  }

  private func stopDisplayLink() {
    displayLink?.invalidate()
    displayLink = nil
    linkProxy = nil
    lastTickTime = 0
  }

  func configure(_ p: BarPhase, animate: Bool) {
    let wasHidden = !activeRunning
    phase = p

    let label: String
    let targetW: CGFloat
    let targetH: CGFloat
    var badgeTitle: String?

    switch p {
    case .listening(.rewrite, nil):
      isListening = true
      isNotice = false
      targetVoiceMode = .rewrite
      label = "正在录音改写，左侧取消，右侧完成"
      targetW = 102
      targetH = 26
      badgeTitle = "改写"
    case .listening(let mode, let prompt):
      isListening = true
      isNotice = false
      targetVoiceMode = mode
      label = (prompt ?? "正在录音") + "，左侧取消，右侧完成"
      targetW = 102
      targetH = 26
      if mode != .dictate || prompt != nil {
        badgeTitle = prompt ?? (mode == .rewrite ? "改写" : "自动翻译")
      }
    case .thinking:
      isListening = false
      isNotice = false
      targetVoiceMode = .dictate
      label = "整理中"
      let textW = (label as NSString).size(withAttributes: [
        .font: NSFont.systemFont(ofSize: 10.5, weight: .medium)
      ]).width
      targetW = min(bounds.width - 24, max(80, ceil(textW) + 40))
      targetH = 26
    case .rewriting:
      isListening = false
      isNotice = false
      targetVoiceMode = .rewrite
      label = "改写中"
      let textW = (label as NSString).size(withAttributes: [
        .font: NSFont.systemFont(ofSize: 10.5, weight: .medium)
      ]).width
      targetW = min(bounds.width - 24, max(80, ceil(textW) + 40))
      targetH = 26
    case .processing(let message):
      isListening = false
      isNotice = false
      label = message
      let textW = (message as NSString).size(withAttributes: [
        .font: NSFont.systemFont(ofSize: 10.5, weight: .medium)
      ]).width
      targetW = min(bounds.width - 24, max(86, ceil(textW) + 40))
      targetH = 26
    case .notice(let message):
      isListening = false
      isNotice = true
      targetVoiceMode = .dictate
      label = message
      let textW = (message as NSString).size(withAttributes: [
        .font: NSFont.systemFont(ofSize: 10.5, weight: .medium)
      ]).width
      targetW = min(bounds.width - 24, max(94, ceil(textW) + 36))
      targetH = 26
    }

    targetPalette = ModePalette.forMode(targetVoiceMode)
    currentStatusLabel = label
    setAccessibilityLabel(label)

    if let badgeTitle {
      hasBadge = true
      let textW = (badgeTitle as NSString).size(withAttributes: [
        .font: NSFont.systemFont(ofSize: 10, weight: .medium)
      ]).width
      lastBadgeWidth = min(bounds.width - 24, max(54, ceil(textW) + 24))
      badgeText.string = badgeTitle
      badgeProgress.target = 1
    } else {
      hasBadge = false
      badgeProgress.target = 0
    }

    pillWidth.target = targetW
    pillHeight.target = targetH
    listeningMix.target = isListening ? 1 : 0
    processingMix.target = (!isListening && !isNotice) ? 1 : 0
    noticeMix.target = isNotice ? 1 : 0

    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    if !animate || reduceMotion {
      pillWidth.snap(targetW)
      pillHeight.snap(targetH)
      appearProgress.snap(1)
      listeningMix.snap(listeningMix.target)
      processingMix.snap(processingMix.target)
      noticeMix.snap(noticeMix.target)
      badgeProgress.snap(badgeProgress.target)
      currentPalette = targetPalette
    } else if wasHidden {
      pillWidth.snap(targetW * 0.92)
      pillWidth.target = targetW
      pillHeight.snap(targetH)
      appearProgress.snap(0.01)
      appearProgress.target = 1
      listeningMix.snap(listeningMix.target)
      processingMix.snap(processingMix.target)
      noticeMix.snap(noticeMix.target)
      badgeProgress.snap(badgeProgress.target)
      currentPalette = targetPalette
      targetSample = .silent
      sLevel = 0
      prevSLevel = 0
      sLow = 0
      sMid = 0
      sHigh = 0
      sAura = 0
      pearls.removeAll()
      history = Array(repeating: 0, count: 64)
    }

    if !isListening {
      hoveredControl = 0
      pressedControl = 0
      leftHover.target = 0
      rightHover.target = 0
      leftPress.target = 0
      rightPress.target = 0
    }

    syncLayers(reduceMotion: reduceMotion)
    canvasLayer.displayIfNeeded()
    setActive(true)
  }

  func meter(_ input: Float) {
    let v = max(0, min(1, input))
    meter(VoiceSample(
      level: v,
      low: min(1, v * 1.05),
      mid: min(1, v * 0.94),
      high: min(1, max(0, v - 0.14) * 1.15)
    ))
  }

  func meter(_ sample: VoiceSample) {
    targetSample = VoiceSample(
      level: max(0, min(1, sample.level)),
      low: max(0, min(1, sample.low)),
      mid: max(0, min(1, sample.mid)),
      high: max(0, min(1, sample.high))
    )
    if displayLink == nil {
      // Headless or pre-displayLink fallback step
      stepPhysics(dt: 1.0 / 60.0, timestamp: CACurrentMediaTime())
      canvasLayer.displayIfNeeded()
    }
  }

  fileprivate func stepFrame(_ link: CADisplayLink) {
    let t = link.targetTimestamp
    let dt: Double
    if lastTickTime <= 0 {
      dt = max(1.0 / 240.0, min(1.0 / 24.0, link.targetTimestamp - link.timestamp))
    } else {
      dt = max(1.0 / 240.0, min(1.0 / 24.0, t - lastTickTime))
    }
    lastTickTime = t
    onFrame?(t)

    if let provider = sampleProvider {
      let s = provider()
      targetSample = VoiceSample(
        level: max(0, min(1, s.level)),
        low: max(0, min(1, s.low)),
        mid: max(0, min(1, s.mid)),
        high: max(0, min(1, s.high))
      )
    }

    stepPhysics(dt: CGFloat(dt), timestamp: t)
  }

  private func stepPhysics(dt: CGFloat, timestamp: Double) {
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    // Palette crossfade
    let palBlend = min(1, dt * 8.5)
    currentPalette = currentPalette.lerp(to: targetPalette, t: palBlend)

    // Springs
    if !reduceMotion {
      pillWidth.step(dt: dt, stiffness: 340, damping: 28)
      pillHeight.step(dt: dt, stiffness: 340, damping: 28)
      appearProgress.step(dt: dt, stiffness: 360, damping: 27)
      listeningMix.step(dt: dt, stiffness: 300, damping: 28)
      processingMix.step(dt: dt, stiffness: 300, damping: 28)
      noticeMix.step(dt: dt, stiffness: 320, damping: 29)
      badgeProgress.step(dt: dt, stiffness: 320, damping: 27)
      leftHover.step(dt: dt, stiffness: 420, damping: 32)
      rightHover.step(dt: dt, stiffness: 420, damping: 32)
      leftPress.step(dt: dt, stiffness: 560, damping: 34)
      rightPress.step(dt: dt, stiffness: 560, damping: 34)
    }

    // Asymmetric envelope follower
    func smooth(_ current: CGFloat, target: Float, attack: CGFloat, release: CGFloat) -> CGFloat {
      let tgt = CGFloat(target)
      let tau = tgt > current ? attack : release
      let alpha = 1 - exp(-dt / max(0.004, tau))
      return current + (tgt - current) * alpha
    }

    prevSLevel = sLevel
    sLevel = smooth(sLevel, target: targetSample.level, attack: 0.022, release: 0.145)
    sLow = smooth(sLow, target: targetSample.low, attack: 0.024, release: 0.160)
    sMid = smooth(sMid, target: targetSample.mid, attack: 0.020, release: 0.135)
    sHigh = smooth(sHigh, target: targetSample.high, attack: 0.016, release: 0.110)
    sAura = smooth(sAura, target: Float(sLevel), attack: 0.080, release: 0.350)

    if !reduceMotion {
      // C1 continuous incremental phase integration
      phase1 += dt * (1.7 + 4.8 * sLevel + 2.2 * sLow)
      phase2 += dt * (2.4 + 6.2 * sMid + 2.6 * sLevel)
      phase3 += dt * (3.8 + 8.4 * sHigh)
      idleBreath += dt * 1.45
      loomPhase += dt * 1.15
      shimmerPhase = (shimmerPhase + dt / 1.8).truncatingRemainder(dividingBy: 1.0)

      // Continuous fractional scrolling history buffer
      let scrollRate = 16 + 22 * sLevel
      historyFrac += dt * scrollRate
      while historyFrac >= 1 {
        historyFrac -= 1
        history[historyHead] = sLevel
        historyHead = (historyHead + 1) % history.count
      }

      // Syllable glide pearl onset detection
      if isListening && sLevel - prevSLevel > 0.050 && sLevel > 0.18
        && timestamp - lastPearlTime > 0.14 && pearls.count < 3
      {
        pearls.append(SyllablePearl(progress: 0, duration: 0.44, strength: min(1, sLevel * 1.15)))
        lastPearlTime = timestamp
      }

      // Advance pearls
      var idx = pearls.count - 1
      while idx >= 0 {
        pearls[idx].progress += dt
        if pearls[idx].progress >= pearls[idx].duration {
          pearls.remove(at: idx)
        }
        idx -= 1
      }
    } else {
      idleBreath += dt * 0.9
    }

    syncLayers(reduceMotion: reduceMotion)
  }

  private func syncLayers(reduceMotion: Bool) {
    let w = max(40, pillWidth.value)
    let h = max(24, pillHeight.value)
    let corner = h * 0.5

    let app = max(0, min(1, appearProgress.value))
    let scale = 0.88 + 0.12 * app
    let yOffset = -5.0 * (1 - app)

    CATransaction.begin()
    CATransaction.setDisableActions(true)

    let containerRect = CGRect(x: rx - w * 0.5, y: pillBottomY + yOffset, width: w, height: h)
    pillContainer.bounds = CGRect(origin: .zero, size: containerRect.size)
    pillContainer.position = CGPoint(x: containerRect.midX, y: containerRect.midY)
    pillContainer.transform = CATransform3DMakeScale(scale, scale, 1)
    pillContainer.opacity = Float(app)

    pillClip.frame = CGRect(origin: .zero, size: containerRect.size)
    pillClip.cornerRadius = corner
    pillBg.frame = pillClip.bounds

    // Ambient outer glow reactive to voice aura & mode palette
    let glowInset: CGFloat = 2
    glowLayer.frame = CGRect(
      x: glowInset, y: glowInset,
      width: max(4, w - glowInset * 2), height: max(4, h - glowInset * 2)
    )
    glowLayer.cornerRadius = corner - 1
    let glowAlpha = Float(0.12 + 0.30 * sAura * listeningMix.value + 0.14 * processingMix.value)
    glowLayer.shadowColor = currentPalette.glow.cgColor
    glowLayer.shadowOpacity = glowAlpha
    glowLayer.shadowRadius = 9 + 7 * sAura

    // Precision specular hairline rim
    pillRim.frame = pillClip.bounds
    pillRimMask.frame = pillClip.bounds
    pillRimMask.path = CGPath(
      roundedRect: pillClip.bounds.insetBy(dx: 0.45, dy: 0.45),
      cornerWidth: corner - 0.45, cornerHeight: corner - 0.45,
      transform: nil
    )
    let rimTopColor = RGBA(r: 0.97, g: 0.95, b: 0.91, a: 0.22)
      .lerp(to: currentPalette.counter.withAlpha(0.42), t: 0.42 * sAura)
    pillRim.colors = [
      rimTopColor.cgColor,
      RGBA(r: 0.97, g: 0.95, b: 0.91, a: 0.05).cgColor,
    ]

    // Acoustic canvas
    canvasLayer.frame = pillClip.bounds
    canvasLayer.state = AcousticCanvasLayer.RenderState(
      palette: currentPalette,
      level: sLevel,
      low: sLow,
      mid: sMid,
      high: sHigh,
      aura: sAura,
      phase1: phase1,
      phase2: phase2,
      phase3: phase3,
      idleBreath: idleBreath,
      loomPhase: loomPhase,
      shimmerPhase: shimmerPhase,
      listeningMix: listeningMix.value,
      processingMix: processingMix.value,
      noticeMix: noticeMix.value,
      statusLabel: currentStatusLabel,
      reduceMotion: reduceMotion,
      history: history,
      historyHead: historyHead,
      historyFrac: historyFrac,
      pearls: pearls
    )
    canvasLayer.setNeedsDisplay()

    // Left (×) & Right (✓) interactive buttons
    let showButtons = listeningMix.value > 0.02
    leftBtn.isHidden = !showButtons
    rightBtn.isHidden = !showButtons
    if showButtons {
      let btnSize: CGFloat = 18
      let btnY = (h - btnSize) * 0.5
      let lScale = 1 + 0.06 * leftHover.value - 0.10 * leftPress.value
      let rScale = 1 + 0.06 * rightHover.value - 0.08 * rightPress.value

      leftBtn.bounds = CGRect(x: 0, y: 0, width: btnSize, height: btnSize)
      leftBtn.position = CGPoint(x: 4 + btnSize * 0.5, y: btnY + btnSize * 0.5)
      leftBtn.transform = CATransform3DMakeScale(lScale, lScale, 1)
      leftBtn.opacity = Float(listeningMix.value)
      let lBg = RGBA(r: 0.957, g: 0.937, b: 0.890, a: 0.09)
        .lerp(to: RGBA(r: 0.922, g: 0.439, b: 0.400, a: 0.30), t: leftHover.value)
      leftBtn.backgroundColor = lBg.cgColor
      crossLayer.frame = leftBtn.bounds

      rightBtn.bounds = CGRect(x: 0, y: 0, width: btnSize, height: btnSize)
      rightBtn.position = CGPoint(x: w - 4 - btnSize * 0.5, y: btnY + btnSize * 0.5)
      rightBtn.transform = CATransform3DMakeScale(rScale, rScale, 1)
      rightBtn.opacity = Float(listeningMix.value)
      let rBg = RGBA(r: 0.953, g: 0.933, b: 0.886, a: 1.0)
        .lerp(to: currentPalette.primary.lerp(to: RGBA(r: 1, g: 1, b: 1, a: 1), t: 0.4), t: rightHover.value)
      rightBtn.backgroundColor = rBg.cgColor
      checkLayer.frame = rightBtn.bounds
    }

    // Floating mode badge
    let bProg = max(0, min(1, badgeProgress.value))
    badgeContainer.isHidden = bProg <= 0.02
    if bProg > 0.02 {
      let bw = lastBadgeWidth
      let bh: CGFloat = 18
      let by = pillBottomY + h + 5 * bProg + yOffset
      badgeContainer.frame = CGRect(x: rx - bw * 0.5, y: by, width: bw, height: bh)
      badgeContainer.opacity = Float(bProg * app)
      badgeBg.frame = badgeContainer.bounds
      badgeRim.frame = badgeContainer.bounds
      badgeRimMask.frame = badgeContainer.bounds
      badgeRimMask.path = CGPath(
        roundedRect: badgeContainer.bounds.insetBy(dx: 0.4, dy: 0.4),
        cornerWidth: 8.6, cornerHeight: 8.6, transform: nil
      )
      badgeDot.frame = CGRect(x: 7, y: (bh - 4.4) * 0.5, width: 4.4, height: 4.4)
      badgeDot.backgroundColor = currentPalette.counter.cgColor
      badgeText.frame = CGRect(x: 15, y: (bh - 13) * 0.5, width: bw - 22, height: 13)
    }

    CATransaction.commit()
  }

  private func controlAt(_ point: NSPoint) -> Int {
    guard case .listening = phase else { return 0 }
    let w = pillWidth.value
    let h = pillHeight.value
    let leftX = rx - w * 0.5
    let rightX = rx + w * 0.5
    guard point.y >= pillBottomY - 4 && point.y <= pillBottomY + h + 4 else { return 0 }
    if point.x >= leftX - 4 && point.x <= leftX + 25 { return 1 }
    if point.x >= rightX - 25 && point.x <= rightX + 4 { return 2 }
    return 0
  }

  override func mouseMoved(with event: NSEvent) {
    let hit = controlAt(convert(event.locationInWindow, from: nil))
    hoveredControl = hit
    leftHover.target = hit == 1 ? 1 : 0
    rightHover.target = hit == 2 ? 1 : 0
  }

  override func mouseExited(with event: NSEvent) {
    hoveredControl = 0
    leftHover.target = 0
    rightHover.target = 0
  }

  override func mouseDown(with event: NSEvent) {
    let hit = controlAt(convert(event.locationInWindow, from: nil))
    pressedControl = hit
    leftPress.target = hit == 1 ? 1 : 0
    rightPress.target = hit == 2 ? 1 : 0
  }

  override func mouseDragged(with event: NSEvent) {
    guard pressedControl != 0 else { return }
    let hit = controlAt(convert(event.locationInWindow, from: nil))
    leftPress.target = (pressedControl == 1 && hit == 1) ? 1 : 0
    rightPress.target = (pressedControl == 2 && hit == 2) ? 1 : 0
  }

  override func mouseUp(with event: NSEvent) {
    let hit = controlAt(convert(event.locationInWindow, from: nil))
    let actionTarget = pressedControl
    pressedControl = 0
    leftPress.target = 0
    rightPress.target = 0
    if actionTarget == 1 && hit == 1 {
      cancel()
    } else if actionTarget == 2 && hit == 2 {
      finish()
    }
  }
}

final class VoiceOverlay {
  let panel: NSPanel
  let bar: VoiceBar
  private var generation = 0
  private static let barSize = NSSize(width: 320, height: 84)

  init() {
    let frame = NSRect(origin: .zero, size: Self.barSize)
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

  private func restoreBar() {
    guard panel.contentView !== bar else { return }
    let x = panel.frame.midX
    panel.contentView = bar
    panel.setFrame(
      NSRect(
        x: x - Self.barSize.width * 0.5, y: panel.frame.minY,
        width: Self.barSize.width, height: Self.barSize.height),
      display: false)
  }

  func choose(_ options: [(String, () -> Void)]) {
    generation += 1
    bar.setActive(false)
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
    let center = panel.frame.midX
    let bottom = panel.frame.minY
    panel.contentView = content
    panel.setFrame(NSRect(x: center - width / 2, y: bottom, width: width, height: height),
      display: true)
  }

  func show(_ p: BarPhase, on screen: NSScreen? = nil) {
    generation += 1
    restoreBar()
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
      panel.setFrameOrigin(
        NSPoint(x: round(frame.midX - Self.barSize.width * 0.5), y: frame.minY))
      panel.alphaValue = 1
      panel.orderFrontRegardless()
    }
    panel.alphaValue = 1
    bar.configure(p, animate: true)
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
    NSAnimationContext.runAnimationGroup { c in
      c.duration = 0.10
      panel.animator().alphaValue = 0
    } completionHandler: { [weak self] in
      guard let self, self.generation == token else { return }
      self.panel.orderOut(nil)
      self.restoreBar()
      self.panel.alphaValue = 1
    }
  }
}

private final class ChoiceButton: NSButton {
  var performChoice: () -> Void = {}
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  @objc func choose() { performChoice() }
}
