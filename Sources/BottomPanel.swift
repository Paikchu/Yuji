import AppKit

/// The recording and file windows have different transparent margins. Only the
/// visible capsule participates in the transition, anchored at its bottom edge.
struct VoiceHandoff {
  let window: NSWindow
  let size: CGSize
}

/// Align the visible content of both panels, excluding the voice bar's transparent shadow margin.
struct BottomPanelPlacement {
  static let gap: CGFloat = 18
  let visible: NSRect

  init(visible: NSRect) {
    self.visible = visible
  }

  @MainActor init?(screen: NSScreen? = nil) {
    guard let target = screen ?? NSScreen.screens.first(where: {
      NSMouseInRect(NSEvent.mouseLocation, $0.frame, false)
    }) ?? NSScreen.main else { return nil }
    self.init(visible: target.visibleFrame)
  }

  func frame(size: NSSize, bottomInset: CGFloat = 0) -> NSRect {
    NSRect(x: round(visible.midX - size.width / 2),
           y: round(visible.minY + Self.gap - bottomInset),
           width: size.width, height: size.height)
  }
}

/// Shared by the Core Animation voice bar and the SwiftUI file task bar.
enum BottomPanelStyle {
  static let fileWidth: CGFloat = 268
  static let fileHeight: CGFloat = 52
  static let mint = NSColor(srgbRed: 0.46, green: 0.93, blue: 0.77, alpha: 1)
  static let blue = NSColor(srgbRed: 0.54, green: 0.78, blue: 1, alpha: 1)
  static let amber = NSColor(srgbRed: 1, green: 0.77, blue: 0.49, alpha: 1)
  static let foreground = NSColor(white: 1, alpha: 0.96)
  static let ink = NSColor(white: 0.08, alpha: 1)
  static let surface = [
    NSColor(srgbRed: 0.153, green: 0.165, blue: 0.18, alpha: 0.98),
    NSColor(srgbRed: 0.074, green: 0.082, blue: 0.092, alpha: 0.99),
  ]
  static let border = NSColor(white: 1, alpha: 0.19)
  static let borderWidth: CGFloat = 0.7
  static let shadowOpacity = 0.32
  static let shadowRadius: CGFloat = 8
  static let shadowDrop: CGFloat = 3
  static let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
  static let buttonSize: CGFloat = 24
  static let hitSize: CGFloat = 34
  static let cancelFill = NSColor(white: 1, alpha: 0.13)
  static let cancelHover = NSColor(srgbRed: 0.88, green: 0.34, blue: 0.34, alpha: 0.62)
  static let cancelStroke = NSColor(white: 1, alpha: 0.93)

  static func pulse(time: Double, offset: Double = 0) -> CGFloat {
    0.5 + 0.5 * cos(time * 5.6 - offset * 1.15)
  }
}
