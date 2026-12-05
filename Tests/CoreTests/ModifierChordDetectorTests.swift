import Testing
@testable import Core

struct ModifierChordDetectorTests {
    let fnShift: Shortcut.Modifiers = [.function, .shift]

    func detector() -> ModifierChordDetector {
        var detector = ModifierChordDetector()
        detector.chords = [fnShift]
        return detector
    }

    @Test func firesOnReleaseInEitherOrder() {
        var d = detector()
        #expect(d.flagsChanged(.function) == nil)
        #expect(d.flagsChanged(fnShift) == nil)
        #expect(d.flagsChanged(.function) == fnShift)
        #expect(d.flagsChanged([]) == nil)

        #expect(d.flagsChanged(.shift) == nil)
        #expect(d.flagsChanged(fnShift) == nil)
        #expect(d.flagsChanged([]) == fnShift)
    }

    @Test func keyPressCancels() {
        // fn⇧← selects to the line start: must not switch the language.
        var d = detector()
        _ = d.flagsChanged(.function)
        _ = d.flagsChanged(fnShift)
        d.keyDown()
        #expect(d.flagsChanged(.function) == nil)
        #expect(d.flagsChanged([]) == nil)
    }

    @Test func extraModifierCancels() {
        var d = detector()
        _ = d.flagsChanged(fnShift)
        #expect(d.flagsChanged([.function, .shift, .command]) == nil)
        #expect(d.flagsChanged(fnShift) == nil)  // reached by releasing ⌘: not armed
        #expect(d.flagsChanged([]) == nil)
    }

    @Test func singleModifierDoesNothing() {
        var d = detector()
        #expect(d.flagsChanged(.shift) == nil)
        #expect(d.flagsChanged([]) == nil)
    }

    @Test func firesAgainWhileFnIsHeld() {
        var d = detector()
        _ = d.flagsChanged(.function)
        _ = d.flagsChanged(fnShift)
        #expect(d.flagsChanged(.function) == fnShift)
        _ = d.flagsChanged(fnShift)
        #expect(d.flagsChanged(.function) == fnShift)
    }
}
