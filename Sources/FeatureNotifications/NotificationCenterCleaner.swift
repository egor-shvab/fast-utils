import ApplicationServices
import Foundation
import OSLog

/// What a Notification Center element's action does, judged by its (localized) name.
enum NotificationActionKind: Equatable {
    case clearAll
    case close

    /// Custom actions come as `Name:Close\nTarget:0x0\nSelector:(null)`; standard ones as `AXPress`.
    static func displayName(_ raw: String) -> String {
        guard raw.hasPrefix("Name:") else { return raw }
        let name = raw.dropFirst("Name:".count)
        return String(name.prefix { $0 != "\n" })
    }

    static func kind(of raw: String) -> Self? {
        let name = displayName(raw).lowercased().replacingOccurrences(of: "ё", with: "е")
            .trimmingCharacters(in: .whitespaces)
        if clearAllNames.contains(name) { return .clearAll }
        if closeNames.contains(name) { return .close }
        return nil
    }

    static let clearAllNames: Set<String> = ["clear all", "очистить все"]
    static let closeNames: Set<String> = ["close", "закрыть"]
}

/// Closes other apps' notifications through Accessibility: there is no public API for it.
/// Notifications are drawn by the `NotificationCenter` process; banners and stacks carry the
/// actions "Close" and "Clear All". Only what is on screen is in the tree: banners, and the list
/// while Notification Center is open (the user chose not to open it for us). Apple reshapes this
/// tree in most macOS releases, so when nothing was closed the tree is logged (structure only:
/// roles, action names, button labels — never the notifications' text).
struct NotificationCenterCleaner: Sendable {
    static let bundleIdentifier = "com.apple.notificationcenterui"

    let pid: pid_t
    let log: Logger

    struct Result: Sendable {
        var closed = 0
        var failed = false
    }

    /// Delay after each action: the stack animates and the tree changes under us.
    static let settleDelay = Duration.milliseconds(350)
    static let maxActions = 40

    func dumpTree() {
        let app = applicationElement()
        var lines: [String] = []
        dump(app, depth: 0, into: &lines)
        log.notice("Notification Center AX tree: \(lines.count, privacy: .public) element(s)")
        for line in lines {
            log.notice("AX \(line, privacy: .public)")
        }
    }

    func clearAll() async -> Result {
        let app = applicationElement()
        var result = Result()
        for _ in 0..<Self.maxActions {
            var found: [(element: AXUIElement, action: String, kind: NotificationActionKind, role: String)] = []
            collect(app, depth: 0, into: &found)
            guard let target = found.first(where: { $0.kind == .clearAll }) ?? found.first(where: { $0.kind == .close })
            else { break }

            let error = AXUIElementPerformAction(target.element, target.action as CFString)
            let name = NotificationActionKind.displayName(target.action)
            log.notice("Perform \"\(name, privacy: .public)\" on \(target.role, privacy: .public): \(error.rawValue, privacy: .public)")
            guard error == .success else {
                result.failed = true
                break
            }
            result.closed += 1
            try? await Task.sleep(for: Self.settleDelay)
        }
        return result
    }

    // MARK: Tree

    private func applicationElement() -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        return app
    }

    private static let maxDepth = 30
    private static let maxElements = 800

    /// The process's own menus: ~190 elements, never a notification.
    private static func skips(role: String) -> Bool { role == kAXMenuBarRole }

    private func dump(_ element: AXUIElement, depth: Int, into lines: inout [String]) {
        guard depth <= Self.maxDepth, lines.count < Self.maxElements else { return }
        let role = string(element, kAXRoleAttribute) ?? "?"
        guard !Self.skips(role: role) else { return }
        var parts = [role]
        if let subrole = string(element, kAXSubroleAttribute) { parts.append("sub=\(subrole)") }
        if let identifier = string(element, kAXIdentifierAttribute) { parts.append("id=\(identifier)") }
        // Labels only for buttons and windows: groups and texts carry the notifications' content.
        if role == kAXButtonRole || role == kAXWindowRole {
            if let title = string(element, kAXTitleAttribute), !title.isEmpty { parts.append("title=\"\(title)\"") }
            if let description = string(element, kAXDescriptionAttribute), !description.isEmpty {
                parts.append("desc=\"\(description)\"")
            }
        }
        if role == kAXStaticTextRole, let value = string(element, kAXValueAttribute) {
            parts.append("text(\(value.count))")
        }
        let actions = actionNames(element).map(NotificationActionKind.displayName)
        if !actions.isEmpty { parts.append("actions=[\(actions.joined(separator: ", "))]") }
        if let frame = frame(element) {
            parts.append("frame=(\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))×\(Int(frame.height)))")
        }
        lines.append(String(repeating: "  ", count: depth) + parts.joined(separator: " "))
        for child in children(element) {
            dump(child, depth: depth + 1, into: &lines)
        }
    }

    private func collect(
        _ element: AXUIElement, depth: Int,
        into found: inout [(element: AXUIElement, action: String, kind: NotificationActionKind, role: String)]
    ) {
        guard depth <= Self.maxDepth else { return }
        let role = string(element, kAXRoleAttribute) ?? "?"
        guard !Self.skips(role: role) else { return }
        for action in actionNames(element) {
            if let kind = NotificationActionKind.kind(of: action) {
                found.append((element, action, kind, role))
            }
        }
        for child in children(element) {
            collect(child, depth: depth + 1, into: &found)
        }
    }

    // MARK: AX helpers

    private func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
              let array = value as? [AnyObject]
        else { return [] }
        return array.compactMap { item in
            CFGetTypeID(item) == AXUIElementGetTypeID() ? (item as! AXUIElement) : nil
        }
    }

    private func actionNames(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success, let names = names as? [String] else { return [] }
        return names
    }

    private func frame(_ element: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue, let sizeValue,
              CFGetTypeID(positionValue) == AXValueGetTypeID(), CFGetTypeID(sizeValue) == AXValueGetTypeID()
        else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &point),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: point, size: size)
    }
}
