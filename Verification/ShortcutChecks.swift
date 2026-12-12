import AppKit
import IOKit.hidsystem

@main struct ShortcutChecks {
  @MainActor static func main() {
    let suite = "local.yuji.shortcuts.check." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let legacy = Data("""
      {"skills":[{"id":"ABEA623C-935F-483C-9113-45B2B0CA724A","name":"周报","instruction":"写周报",
      "shortcut":{"modifiers":[58],"key":13}}],"drafts":[]}
      """.utf8)
    defaults.set(legacy, forKey: "voiceSkills.v2")
    let keys = Hotkeys(defaults: defaults)
    var actions: [ShortcutAction] = []
    keys.toggle = { actions.append($0) }
    var cancelled = 0
    keys.cancel = {
      cancelled += 1
      return true
    }

    func send(
      _ type: CGEventType, _ code: CGKeyCode, _ flags: CGEventFlags = [], repeatKey: Bool = false
    ) -> Bool {
      let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: type == .keyDown)!
      event.flags = flags
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeatKey ? 1 : 0)
      return keys.handle(type, event)
    }
    var currentFlags = CGEventFlags()
    func mod(_ modifier: ShortcutModifier, _ down: Bool) {
      if down { currentFlags.insert(modifier.flag) } else { currentFlags.remove(modifier.flag) }
      _ = send(.flagsChanged, modifier.rawValue, currentFlags)
    }
    func volume(_ down: Bool) {
      let state = down ? NX_KEYDOWN : NX_KEYUP
      let event = NSEvent.otherEvent(
        with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, subtype: Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS),
        data1: Int(NX_KEYTYPE_SOUND_UP) << 16 | Int(state) << 8, data2: -1)!.cgEvent!
      precondition(!keys.handle(event.type, event))
    }
    func tap(_ code: CGKeyCode, _ expected: Bool) {
      precondition(send(.keyDown, code, currentFlags) == expected)
      precondition(send(.keyUp, code, currentFlags) == expected)
    }
    func expect(_ expected: [ShortcutAction], line: UInt = #line) {
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
      precondition(actions == expected, "Unexpected actions on line \(line): \(actions)")
      actions = []
    }

    mod(.fn, true)
    expect([])
    mod(.fn, false)
    expect([.voice(.dictate)])
    mod(.fn, true)
    volume(true)
    volume(false)
    mod(.fn, false)
    volume(true)
    mod(.fn, true)
    mod(.fn, false)
    volume(false)
    expect([])
    _ = send(.flagsChanged, 55, ShortcutModifier.leftCommand.flag)
    // Simulate a lost Command release before the next Fn press.
    mod(.fn, true)
    mod(.fn, false)
    expect([.voice(.dictate)])
    // Shift was already down when the tap started. Its side may be unknown.
    for shift in [CGEventFlags.maskShift, .maskShift.union(ShortcutModifier.leftShift.flag)] {
      _ = send(.flagsChanged, 63, shift.union(.maskSecondaryFn))
      _ = send(.flagsChanged, 63, shift)
      mod(.leftShift, false)
      expect(shift == .maskShift ? [] : [.voice(.translate)])
    }
    mod(.fn, true)
    mod(.fn, false)
    expect([.voice(.dictate)])
    mod(.fn, true)
    precondition(send(.keyDown, 49, .maskSecondaryFn))
    precondition(send(.keyDown, 49, .maskSecondaryFn, repeatKey: true))
    mod(.fn, false)
    precondition(send(.keyUp, 49))
    expect([.voice(.rewrite)])
    tap(49, false)
    for first in [ShortcutModifier.fn, .leftShift] {
      let second: ShortcutModifier = first == .fn ? .leftShift : .fn
      mod(first, true)
      mod(second, true)
      mod(first, false)
      mod(second, false)
      expect([.voice(.translate)])
    }
    mod(.leftControl, true)
    mod(.leftOption, true)
    tap(49, false)
    mod(.leftShift, true)
    tap(49, false)
    mod(.leftShift, false)
    mod(.leftOption, false)
    mod(.leftControl, false)
    expect([])

    keys.record(.voice(.dictate))
    mod(.rightCommand, true)
    mod(.rightCommand, false)
    keys.record(.voice(.translate))
    mod(.rightCommand, true)
    tap(38, true)  // J
    mod(.rightCommand, false)
    precondition(keys.bindings.translate == Shortcut(modifiers: [.rightCommand], key: 38))
    expect([])
    mod(.rightCommand, true)
    mod(.rightCommand, false)
    expect([.voice(.dictate)])
    mod(.rightCommand, true)
    tap(38, true)
    mod(.rightCommand, false)
    expect([.voice(.translate)])
    mod(.rightCommand, true)
    tap(8, false)  // Copy reaches the foreground app.
    mod(.rightCommand, false)
    mod(.leftCommand, true)
    tap(38, false)
    mod(.leftCommand, false)
    precondition(send(.flagsChanged, 63, .maskSecondaryFn))
    precondition(send(.flagsChanged, 63))
    expect([])

    keys.record(.voice(.translate))
    mod(.rightCommand, true)
    mod(.rightCommand, false)
    precondition(keys.editor == .conflict(.voice(.translate), with: .voice(.dictate)))
    keys.record(.voice(.rewrite))
    mod(.rightCommand, true)
    tap(38, true)
    mod(.rightCommand, false)
    precondition(keys.editor == .conflict(.voice(.rewrite), with: .voice(.translate)))
    let previous = keys.bindings
    keys.record(.voice(.dictate))
    tap(53, true)
    precondition(keys.editor == .idle && keys.bindings == previous && cancelled == 0)
    keys.record(.voice(.dictate))
    tap(0, true)
    let letter = Shortcut(modifiers: [], key: 0)
    precondition(keys.editor == .confirm(.voice(.dictate), letter) && keys.bindings == previous)
    keys.endEditing()
    tap(0, false)
    keys.record(.voice(.dictate))
    tap(0, true)
    keys.confirm()
    precondition(Hotkeys(defaults: defaults).bindings.dictate == letter)
    precondition(send(.keyDown, 0))
    precondition(send(.keyDown, 0, repeatKey: true))
    precondition(send(.keyUp, 0))
    expect([.voice(.dictate)])
    mod(.leftShift, true)
    tap(0, false)
    mod(.leftShift, false)
    expect([])
    precondition(!send(.keyDown, 53, [.maskCommand, .maskAlternate]))
    precondition(!send(.keyUp, 53))
    precondition(cancelled == 0)
    tap(53, true)
    precondition(cancelled == 1)
    keys.restoreDefaults()
    precondition(Hotkeys(defaults: defaults).bindings == ShortcutBindings())
    let rewrite = Shortcut(modifiers: [.fn], key: 49)
    let clipboardPreset = Shortcut(modifiers: [.fn], key: 9)
    for occupied in [false, true] {
      var old = ShortcutBindings()
      old.dictate = Shortcut(modifiers: [.rightCommand])
      if occupied {
        old.dictate = clipboardPreset
        old.translate = rewrite
      }
      var json = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
      json.removeValue(forKey: "rewrite")
      json.removeValue(forKey: "clipboard")
      defaults.set(try! JSONSerialization.data(withJSONObject: json), forKey: "voiceShortcuts")
      let migrated = Hotkeys(defaults: defaults).bindings
      precondition(migrated.dictate == old.dictate && migrated.translate == old.translate)
      precondition(migrated.rewrite == (occupied ? nil : rewrite))
      precondition(migrated.clipboard == (occupied ? nil : clipboardPreset))
      precondition(try! JSONDecoder().decode(
        ShortcutBindings.self, from: JSONEncoder().encode(migrated)) == migrated)
    }
    defaults.removeObject(forKey: "voiceShortcuts")
    keys.restoreDefaults()
    mod(.fn, true)
    precondition(send(.keyDown, 9, .maskSecondaryFn))
    mod(.fn, false)
    precondition(send(.keyUp, 9))
    expect([.clipboard])
    keys.record(.voice(.translate))
    mod(.fn, true)
    tap(9, true)
    mod(.fn, false)
    precondition(keys.editor == .conflict(.voice(.translate), with: .clipboard))
    keys.endEditing()
    keys.clearClipboardShortcut()
    precondition(keys.bindings.clipboard == nil)
    mod(.fn, true)
    tap(9, false)
    mod(.fn, false)
    expect([])
    keys.restoreDefaults()
    precondition(Hotkeys(defaults: defaults).bindings.clipboard == clipboardPreset)
    tap(0, false)
    expect([])
    defaults.removeObject(forKey: "voiceShortcuts")
    mod(.leftOption, true)
    tap(13, false)
    mod(.leftOption, false)
    expect([])
    precondition(defaults.data(forKey: "voiceSkills.v2") == legacy)
    print(
      "Passed shortcut activation, event forwarding, recording, conflict, confirmation and persistence checks"
    )
  }
}
