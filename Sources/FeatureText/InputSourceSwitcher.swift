import Carbon
import OSLog

/// Switches the system keyboard layout. Text Input Sources must only be called on the main
/// thread (two threads at once abort the process), hence `@MainActor`.
@MainActor
enum InputSourceSwitcher {
    /// Selects the first enabled keyboard layout for `language` ("ru", "en"). `false` if none.
    @discardableResult
    static func select(language: String) -> Bool {
        let filter = [kTISPropertyInputSourceType: kTISTypeKeyboardLayout] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] else {
            return false
        }
        for source in list {
            guard let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages) else { continue }
            let languages = Unmanaged<CFArray>.fromOpaque(pointer).takeUnretainedValue() as? [String] ?? []
            if languages.first == language {
                return TISSelectInputSource(source) == noErr
            }
        }
        return false
    }

    /// Selects the next keyboard input source after the current one, in System Settings order,
    /// wrapping around. `false` if there is nothing to switch to.
    @discardableResult
    static func selectNext() -> Bool {
        let filter = [
            kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource!,
            kTISPropertyInputSourceIsSelectCapable: kCFBooleanTrue!,
        ] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource],
              list.count > 1 else { return false }
        let currentID = id(of: TISCopyCurrentKeyboardInputSource().takeRetainedValue())
        let index = list.firstIndex { id(of: $0) == currentID } ?? -1
        let next = list[(index + 1) % list.count]
        return TISSelectInputSource(next) == noErr
    }

    private static func id(of source: TISInputSource) -> String? {
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }
}
