import AppKit
import Core
import Observation
import OSLog
import SwiftUI

/// Closes the notifications on screen: banners, and everything in Notification Center while it
/// is open — by a shortcut or a five-finger tap on the trackpad.
public final class NotificationsFeature: Feature {
    public static let id: FeatureID = "notifications"

    private let context: AppContext
    private let log: Logger
    let settings: NotificationsSettings
    private var gestureToken: TrackpadGestureService.Token?
    private var isRunning = false
    private var isClearing = false

    public init(context: AppContext) {
        self.context = context
        log = context.logger(Self.id.rawValue)
        settings = NotificationsSettings(store: context.settings.scoped(Self.id))
        settings.onChange = { [weak self] in self?.applyGesture() }
    }

    public var title: String { String(localized: "feature.notifications.title") }
    public var icon: String { "bell.slash" }
    public var summary: String { String(localized: "feature.notifications.summary") }
    public var tint: Color { .red }
    public var requiredPermissions: Set<Permission> { [.accessibility] }

    public var actions: [FeatureAction] {
        [
            FeatureAction(id: "notifications.clearAll", title: String(localized: "notifications.action.clearAll")) { [weak self] _ in
                await self?.clearAll()
                return .none
            },
        ]
    }

    public var settingsView: AnyView? {
        AnyView(NotificationsSettingsView(settings: settings, gesturesAvailable: context.trackpad.isAvailable))
    }

    public func start() async {
        isRunning = true
        applyGesture()
    }

    public func stop() async {
        isRunning = false
        applyGesture()
    }

    private func applyGesture() {
        let wanted = isRunning && settings.fiveFingerTap
        if wanted, gestureToken == nil {
            gestureToken = context.trackpad.onTap(fingers: 5) { [weak self] in
                guard let self else { return }
                Task { await self.clearAll() }
            }
        } else if !wanted, let token = gestureToken {
            context.trackpad.remove(token)
            gestureToken = nil
        }
    }

    func clearAll() async {
        guard !isClearing else { return }
        isClearing = true
        defer { isClearing = false }

        guard context.permissions.status(of: .accessibility) == .granted else {
            context.hud.show(String(localized: "notifications.hud.noPermission"), style: .error)
            context.permissions.request(.accessibility)
            return
        }
        guard let app = NSRunningApplication.runningApplications(
            withBundleIdentifier: NotificationCenterCleaner.bundleIdentifier
        ).first else {
            log.error("Notification Center process not found")
            context.hud.show(String(localized: "notifications.hud.nothing"), icon: "bell", style: .info)
            return
        }

        let cleaner = NotificationCenterCleaner(pid: app.processIdentifier, log: log)
        let started = ContinuousClock.now
        let result = await Task.detached {
            let result = await cleaner.clearAll()
            // Nothing closed: either nothing on screen, or macOS changed the tree — log it to see which.
            if result.closed == 0 { cleaner.dumpTree() }
            return result
        }.value
        let elapsed = started.duration(to: .now).components
        let ms = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
        log.notice("Clear notifications: \(result.closed) action(s), failed \(result.failed) in \(ms) ms")

        if result.closed > 0 {
            context.hud.show(String(localized: "notifications.hud.cleared"), icon: "bell.slash", style: .success)
        } else if result.failed {
            context.hud.show(String(localized: "notifications.hud.failed"), style: .error)
        } else {
            context.hud.show(String(localized: "notifications.hud.nothing"), icon: "bell", style: .info)
        }
    }
}

/// Preferences, persisted under `notifications.*`.
@MainActor
@Observable
final class NotificationsSettings {
    var fiveFingerTap: Bool {
        didSet {
            store.set(fiveFingerTap, for: "fiveFingerTap")
            onChange?()
        }
    }

    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private let store: ScopedSettings

    init(store: ScopedSettings) {
        self.store = store
        fiveFingerTap = store.value("fiveFingerTap", default: true)
    }
}

struct NotificationsSettingsView: View {
    @Bindable var settings: NotificationsSettings
    let gesturesAvailable: Bool

    var body: some View {
        Group {
            Section {
                Toggle(String(localized: "notifications.settings.fiveFingerTap"), isOn: $settings.fiveFingerTap)
                    .disabled(!gesturesAvailable)
            } footer: {
                if gesturesAvailable {
                    Text(String(localized: "notifications.settings.footer"))
                } else {
                    Text(String(localized: "notifications.settings.gesturesUnavailable"))
                }
            }
        }
    }
}
