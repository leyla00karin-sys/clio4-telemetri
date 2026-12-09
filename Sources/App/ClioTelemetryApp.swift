import SwiftUI
import UserNotifications

@main
struct ClioTelemetryApp: App {
    @StateObject private var store = TelemetryStore()

    var body: some Scene {
        WindowGroup {
            RootTabView(store: store)
                .preferredColorScheme(.dark)
                .onAppear {
                    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
                }
        }
    }
}
