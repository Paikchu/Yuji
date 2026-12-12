import AppKit
import Combine
import Carbon
import IOKit.hidsystem

@MainActor final class Hotkeys: ObservableObject {
  enum Editor: Equatable {
    case idle
    case recording(ShortcutAction)
    case confirm(ShortcutAction, Shortcut)
    case conflict(ShortcutAction, with: ShortcutAction)
  }

  private enum PressedKey: Hashable {
    case keyboard(CGKeyCode)
    case media(Int)
  }

  @Published private(set) var bindings: ShortcutBindings
  @Published private(set) var editor = Editor.idle
  @Published private(set) var usesFn = false
  var toggle: (ShortcutAction) -> Void = { _ in }

  private var routes: [Shortcut: ShortcutAction] = [:]
  private var registeredKeys: Set<CGKeyCode> = []
  var cancel: () -> Bool = { false }
  var bindingsChanged: () -> Void = {}

  private let defaults: UserDefaults
  private let preference = "voiceShortcuts"
  private var tap: CFMachPort?
  private var localMonitor: Any?
  private static let systemDefined = CGEventType(rawValue: UInt32(NX_SYSDEFINED))!
  private var held: Set<ShortcutModifier> = []
  private var pressed: Set<PressedKey> = []
  private var swallowed: Set<CGKeyCode> = []
  private var modifiersUsed = false
  private var recordedKey: Shortcut?

  private var observers: [(NotificationCenter, NSObjectProtocol)] = []
  private var secureInput = false

  deinit {
    for (center, token) in observers { center.removeObserver(token) }
    if let tap { CFMachPortInvalidate(tap) }
  }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    bindings =
      defaults.data(forKey: preference).flatMap {
        try? JSONDecoder().decode(ShortcutBindings.self, from: $0)
      } ?? ShortcutBindings()
    register()
    func observe(_ center: NotificationCenter, _ name: Notification.Name) {
      let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.resetGesture() }
      }
      observers.append((center, token))
    }
    for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
      NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification,
      NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification] {
      observe(NSWorkspace.shared.notificationCenter, name)
    }
    for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
      observe(DistributedNotificationCenter.default(), Notification.Name(name))
    }
  }

  private func register() {
    routes = [:]
    for mode in VoiceMode.allCases {
      if let shortcut = bindings[mode] { routes[shortcut] = .voice(mode) }
    }
    if let shortcut = bindings.clipboard { routes[shortcut] = .clipboard }
    registeredKeys = Set(routes.keys.compactMap(\.key))
    usesFn = routes.keys.contains { $0.modifiers.contains(.fn) }
  }

  func title(_ action: ShortcutAction) -> String {
    switch action {
    case .voice(let mode): mode.title
    case .clipboard: "剪贴板"
    }
  }

  func clearClipboardShortcut() {
    endEditing()
    var next = bindings
    next.clipboard = nil
    update(next)
  }

  func record(_ mode: ShortcutAction) {
    endEditing()
    editor = .recording(mode)
    if tap == nil {
      localMonitor = NSEvent.addLocalMonitorForEvents(
        matching: [.flagsChanged, .keyDown, .keyUp, .systemDefined]
      ) { [weak self] event in
        guard let cg = event.cgEvent else { return event }
        return self?.handle(cg.type, cg) == true ? nil : event
      }
    }
  }

  func endEditing() {
    recordedKey = nil
    modifiersUsed = !held.isEmpty
    if let localMonitor {
      NSEvent.removeMonitor(localMonitor)
      self.localMonitor = nil
      // Outside recording, this local monitor no longer observes releases.
      if tap == nil { resetGesture() }
    }
    editor = .idle
  }

  func confirm() {
    guard case .confirm(let mode, let shortcut) = editor else { return }
    endEditing()
    save(shortcut, for: mode)
  }

  func restoreDefaults() {
    endEditing()
    update(ShortcutBindings())
  }

  private func save(_ shortcut: Shortcut, for action: ShortcutAction) {
    switch action {
    case .voice(let mode):
      var next = bindings
      next.set(shortcut, for: mode)
      update(next)
    case .clipboard:
      var next = bindings
      next.clipboard = shortcut
      update(next)
    }
  }

  private func update(_ next: ShortcutBindings) {
    bindings = next
    register()
    defaults.set(try! JSONEncoder().encode(next), forKey: preference)
    bindingsChanged()
  }

  private func accept(_ shortcut: Shortcut, for mode: ShortcutAction) {
    endEditing()
    if let other = routes[shortcut], other != mode {
      editor = .conflict(mode, with: other)
    } else if shortcut.typingAction != nil {
      editor = .confirm(mode, shortcut)
    } else {
      save(shortcut, for: mode)
    }
  }

  private func perform(_ shortcut: Shortcut) -> Bool {
    if case .recording(let mode) = editor {
      accept(shortcut, for: mode)
      return true
    }
    if case .confirm = editor { return false }
    guard let mode = routes[shortcut] else {
      return false
    }
    DispatchQueue.main.async { self.toggle(mode) }
    return true
  }

  private func resetGesture() {
    held.removeAll()
    pressed.removeAll()
    swallowed.removeAll()
    modifiersUsed = false
    recordedKey = nil
  }

  private var recording: Bool {
    if case .recording = editor { return true }
    return false
  }

  private static let modifierFamilies: [(CGEventFlags, Set<ShortcutModifier>)] = [
    (.maskCommand, [.leftCommand, .rightCommand]), (.maskControl, [.leftControl, .rightControl]),
    (.maskAlternate, [.leftOption, .rightOption]), (.maskShift, [.leftShift, .rightShift]),
  ]

  private func activeModifiers(in flags: CGEventFlags) -> Set<ShortcutModifier>? {
    var modifiers = held
    // Function and arrow keys may carry the Fn flag even when physical Fn is up.
    for modifier in ShortcutModifier.allCases
    where modifier != .fn && flags.contains(modifier.flag) {
      modifiers.insert(modifier)
    }
    for (flag, sides) in Self.modifierFamilies where flags.contains(flag) && modifiers.isDisjoint(with: sides) {
      return nil
    }
    return modifiers
  }

  private func modifier(_ modifier: ShortcutModifier, flags: CGEventFlags) -> Bool {
    let capture = recording
    if flags.contains(modifier.flag) {
      if held.isEmpty { modifiersUsed = !pressed.isEmpty }
      held.insert(modifier)
      if let modifiers = activeModifiers(in: flags) {
        held = modifiers
      } else {
        modifiersUsed = true
      }
    } else if held.contains(modifier) {
      let chord = modifiersUsed ? nil : activeModifiers(in: flags)
      held.remove(modifier)
      modifiersUsed = true
      if let chord { _ = perform(Shortcut(modifiers: chord)) }
    }
    // Command, Option, Shift and Control must still reach the foreground app.
    return modifier == .fn && (capture || usesFn)
  }

  private func keyDown(_ key: CGKeyCode, flags: CGEventFlags, repeated: Bool) -> Bool {
    if repeated { return swallowed.contains(key) || recording }
    // A fresh physical press supersedes a release hidden by secure input.
    pressed.insert(.keyboard(key))
    swallowed.remove(key)
    modifiersUsed = true
    let consume: Bool
    if key == 53, activeModifiers(in: flags)?.isEmpty == true {
      if recording {
        endEditing()
        consume = true
      } else {
        consume = cancel()
      }
    } else {
      guard recording || registeredKeys.contains(key) else {
        return false
      }
      let shortcut = activeModifiers(in: flags).map { Shortcut(modifiers: $0, key: key) }
      if recording {
        if pressed.count == 1 { recordedKey = shortcut } else { recordedKey = nil }
        consume = true
      } else {
        consume = shortcut.map(perform) ?? false
      }
    }
    if consume { swallowed.insert(key) }
    return consume
  }

  private func updateMediaKey(_ event: CGEvent) {
    guard let media = NSEvent(cgEvent: event),
      media.subtype.rawValue == NX_SUBTYPE_AUX_CONTROL_BUTTONS else { return }
    // Auxiliary key events pack the key type and its up/down transition into data1.
    let key = PressedKey.media(media.data1 >> 16)
    switch (media.data1 >> 8) & 0xff {
    case Int(NX_KEYDOWN):
      pressed.insert(key)
    case Int(NX_KEYUP):
      pressed.remove(key)
    default: return
    }
    modifiersUsed = true
    recordedKey = nil
  }

  func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      resetGesture()
      if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
      return false
    }
    if event.getIntegerValueField(.eventSourceUserData) == editorShortcutEvent { return false }
    let key = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
    // Keep the releasing modifier until modifier() evaluates the chord.
    let changing = type == .flagsChanged ? ShortcutModifier(rawValue: key) : nil
    let stale = held.filter { $0 != changing && !event.flags.contains($0.flag) }
    if !stale.isEmpty {
      held.subtract(stale)
      modifiersUsed = true
      recordedKey = nil
    }
    if tap != nil, type == .flagsChanged {
      for case .keyboard(let code) in pressed
      where !CGEventSource.keyState(.combinedSessionState, key: code) {
        pressed.remove(.keyboard(code))
        swallowed.remove(code)
        if recordedKey?.key == code { recordedKey = nil }
      }
    }
    switch type {
    case .flagsChanged:
      if let mod = ShortcutModifier(rawValue: key) {
        return modifier(mod, flags: event.flags)
      }
      // Caps Lock sends a lock-state transition for each press.
      if key == 57 {
        modifiersUsed = true
        return perform(Shortcut(modifiers: held, key: key))
      }
    case .keyDown:
      return keyDown(
        key, flags: event.flags, repeated: event.getIntegerValueField(.keyboardEventAutorepeat) != 0
      )
    case .keyUp:
      pressed.remove(.keyboard(key))
      modifiersUsed = true
      let consume = swallowed.remove(key) != nil || recording
      if recordedKey?.key == key, let shortcut = recordedKey, case .recording(let mode) = editor {
        accept(shortcut, for: mode)
      }
      return consume
    case Self.systemDefined:
      updateMediaKey(event)
    case .leftMouseDown, .rightMouseDown, .otherMouseDown:
      modifiersUsed = true
    default: break
    }
    return false
  }

  func uninstall() {
    guard let tap else { return }
    CFMachPortInvalidate(tap)
    self.tap = nil
    resetGesture()
  }

  func install() -> Bool {
    let secure = IsSecureEventInputEnabled()
    if secure != secureInput {
      secureInput = secure
      resetGesture()
    }
    if let tap, CFMachPortIsValid(tap), CGEvent.tapIsEnabled(tap: tap) { return true }
    uninstall()
    let events: [CGEventType] = [
      .flagsChanged, .keyDown, .keyUp, Self.systemDefined,
      .leftMouseDown, .rightMouseDown, .otherMouseDown,
    ]
    let mask = events.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
    // Read Fn before macOS handles Globe, with the session tap as a fallback.
    for location in [CGEventTapLocation.cghidEventTap, .cgSessionEventTap] {
      tap = CGEvent.tapCreate(
        tap: location, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
        callback: { _, type, event, context in
          MainActor.assumeIsolated {
            let keys = Unmanaged<Hotkeys>.fromOpaque(context!).takeUnretainedValue()
            return keys.handle(type, event) ? nil : Unmanaged.passUnretained(event)
          }
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
      if let tap {
        if let localMonitor {
          NSEvent.removeMonitor(localMonitor)
          self.localMonitor = nil
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        if CGEvent.tapIsEnabled(tap: tap) { return true }
        uninstall()
      }
    }
    return false
  }
}
