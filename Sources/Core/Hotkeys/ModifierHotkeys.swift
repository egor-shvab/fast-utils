import AppKit

/// Recognizes modifier-only shortcuts (fn⇧, ⌃⌥…) from modifier changes and key presses.
///
/// A chord *arms* when the held modifiers become exactly a registered chord (by pressing,
/// not by releasing extra ones), and *fires* when one of its modifiers is released — so the
/// order of pressing does not matter. Any other key pressed meanwhile (fn⇧← selects to the
/// line start) or an extra modifier cancels it.
struct ModifierChordDetector {
    var chords: Set<Shortcut.Modifiers> = []
    private var armed: Shortcut.Modifiers?
    private var held: Shortcut.Modifiers = []

    /// The held modifiers changed. Returns the chord that fired, if any.
    mutating func flagsChanged(_ modifiers: Shortcut.Modifiers) -> Shortcut.Modifiers? {
        defer { held = modifiers }
        if let chord = armed {
            if modifiers == chord { return nil }
            armed = nil
            if modifiers.isStrictSubset(of: chord) { return chord }
        }
        if chords.contains(modifiers), modifiers.isStrictSuperset(of: held) { armed = modifiers }
        return nil
    }

    /// A non-modifier key was pressed.
    mutating func keyDown() { armed = nil }
}

/// Modifier-only shortcuts through `NSEvent` monitors: global for other apps, local for our
/// own windows. Needs Accessibility (without it the global monitor gets no key events).
/// Monitors exist only while at least one shortcut is registered.
@MainActor
public final class ModifierHotkeyRegistrar: HotkeyRegistrar {
    public var onPress: ((ActionID) -> Void)?

    private var chords: [ActionID: Shortcut.Modifiers] = [:]
    private var detector = ModifierChordDetector()
    private var monitors: [Any] = []

    public init() {}

    public func register(_ shortcut: Shortcut, for id: ActionID) -> Bool {
        guard shortcut.isModifierOnly, !shortcut.modifiers.isEmpty else { return false }
        chords[id] = shortcut.modifiers
        update()
        return true
    }

    public func unregister(_ id: ActionID) {
        guard chords.removeValue(forKey: id) != nil else { return }
        update()
    }

    private func update() {
        detector.chords = Set(chords.values)
        if chords.isEmpty {
            monitors.forEach(NSEvent.removeMonitor)
            monitors = []
        } else if monitors.isEmpty {
            let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
            if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) }
            }) {
                monitors.append(global)
            }
            if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) }
                return event
            }) {
                monitors.append(local)
            }
        }
    }

    private func handle(_ event: NSEvent) {
        if event.type == .keyDown {
            detector.keyDown()
            return
        }
        guard let fired = detector.flagsChanged(Shortcut.Modifiers(modifierOnlyFlags: event.modifierFlags)) else {
            return
        }
        for (id, chord) in chords where chord == fired { onPress?(id) }
    }
}

/// The app's registrar: modifier-only shortcuts go to `ModifierHotkeyRegistrar`, the rest
/// to Carbon hot keys.
@MainActor
public final class SystemHotkeyRegistrar: HotkeyRegistrar {
    public var onPress: ((ActionID) -> Void)? {
        didSet {
            carbon.onPress = onPress
            modifiers.onPress = onPress
        }
    }

    private let carbon = CarbonHotkeyRegistrar()
    private let modifiers = ModifierHotkeyRegistrar()

    public init() {}

    public func register(_ shortcut: Shortcut, for id: ActionID) -> Bool {
        shortcut.isModifierOnly
            ? modifiers.register(shortcut, for: id)
            : carbon.register(shortcut, for: id)
    }

    public func unregister(_ id: ActionID) {
        carbon.unregister(id)
        modifiers.unregister(id)
    }
}
