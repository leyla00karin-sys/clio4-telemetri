import SwiftUI
import UserNotifications

final class AppNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}

@main
struct ClioTelemetryApp: App {
    @StateObject private var store = TelemetryStore()
    private let notificationDelegate = AppNotificationDelegate()

    var body: some Scene {
        WindowGroup {
            RootTabView(store: store)
                .preferredColorScheme(.dark)
                .onAppear {
                    let center = UNUserNotificationCenter.current()
                    center.delegate = notificationDelegate
                    center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
                }
        }
    }
}
