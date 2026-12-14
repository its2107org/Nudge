import SwiftUI
import UserNotifications
import AppIntents

@main
struct NudgeApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var store = ReminderStore.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .task {
                    await AlertScheduler.requestPermissions()
                    await AlertScheduler.rescheduleAll()
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                store.reload()
                store.realignToTimeZone()
                Task { await AlertScheduler.rescheduleAll() }
            }
        }
        // Siri learns new or renamed reminders straight away.
        .onChange(of: store.data.reminders.map(\.title)) { _, _ in
            NudgeShortcuts.updateAppShortcutParameters()
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        MainActor.assumeIsolated { AlertScheduler.registerCategories() }
        NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { _ in
            Task { @MainActor in
                ReminderStore.shared.realignToTimeZone()
                await AlertScheduler.rescheduleAll()
            }
        }
        NudgeShortcuts.updateAppShortcutParameters()
        return true
    }

    // Show reminders even while the app is open.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list, .badge]
    }

    // "Done" pressed on a notification.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == NudgeNotification.doneAction,
              let idString = response.notification.request.content.userInfo[NudgeNotification.reminderKey] as? String,
              let id = UUID(uuidString: idString) else { return }
        let info = response.notification.request.content.userInfo
        let dueAt = (info[NudgeNotification.dueKey] as? Double).map(Date.init(timeIntervalSince1970:))
        let done = await MainActor.run { ReminderStore.shared.markDoneIfDue(id, dueAt: dueAt) != nil }
        if done { await AlertScheduler.rescheduleAll() } else { await AlertScheduler.clearDeliveredBanners() }
    }
}
