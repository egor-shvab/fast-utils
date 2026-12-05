import Core
import Testing
@testable import FeatureNotifications

struct NotificationActionTests {
    @Test func customActionNames() {
        #expect(NotificationActionKind.displayName("Name:Close\nTarget:0x0\nSelector:(null)") == "Close")
        #expect(NotificationActionKind.displayName("AXPress") == "AXPress")
    }

    @Test func kindsInBothLanguages() {
        #expect(NotificationActionKind.kind(of: "Name:Clear All\nTarget:0x0\nSelector:(null)") == .clearAll)
        #expect(NotificationActionKind.kind(of: "Name:Очистить всё\nTarget:0x0\nSelector:(null)") == .clearAll)
        #expect(NotificationActionKind.kind(of: "Name:Закрыть\nTarget:0x0\nSelector:(null)") == .close)
        #expect(NotificationActionKind.kind(of: "close") == .close)
        #expect(NotificationActionKind.kind(of: "AXPress") == nil)
        #expect(NotificationActionKind.kind(of: "Name:Show Details\nTarget:0x0\nSelector:(null)") == nil)
    }
}

@MainActor
struct NotificationsFeatureTests {
    @Test func gestureFollowsSettingAndLifecycle() async {
        let context = AppContext.testing()
        let feature = NotificationsFeature(context: context)
        #expect(context.trackpad.activeHandlerCount == 0)

        await feature.start()
        #expect(context.trackpad.activeHandlerCount == 1)

        feature.settings.fiveFingerTap = false
        #expect(context.trackpad.activeHandlerCount == 0)
        feature.settings.fiveFingerTap = true
        #expect(context.trackpad.activeHandlerCount == 1)

        await feature.stop()
        #expect(context.trackpad.activeHandlerCount == 0)
    }
}
