import SwiftUI
import UIKit
import UserNotifications

// Only local, generic alerts for an observed authenticated terminal transition.
// No push registration, background refresh, deep links or private run data.
enum RunNotifications {
    static let identifier = "thinkframe.run-update"

    static func permission() async -> Bool {
        do {
            return try await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.badge])
        } catch { return false }
    }

    static func post() {
        let content=UNMutableNotificationContent()
        content.title="ThinkFrame"
        content.body="A saved run has an update. Open ThinkFrame to view it."
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier:identifier,content:content,trigger:nil)) { _ in }
    }

    static func clear() {
        let center=UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers:[identifier])
        center.removeDeliveredNotifications(withIdentifiers:[identifier])
    }
}

final class RunNotificationDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application:UIApplication,
        didFinishLaunchingWithOptions launchOptions:[UIApplication.LaunchOptionsKey:Any]?=nil)->Bool {
        UNUserNotificationCenter.current().delegate=self
        return true
    }
    func userNotificationCenter(_ center:UNUserNotificationCenter,willPresent notification:UNNotification,
        withCompletionHandler completionHandler:@escaping (UNNotificationPresentationOptions)->Void) {
        completionHandler(notification.request.identifier==RunNotifications.identifier ? [.banner,.list] : [])
    }
}

struct RunNotificationControl: View {
    @Binding var enabled: Bool
    @State private var requesting=false
    @State private var notice=""
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            Button(enabled ? "Disable local run alerts" : "Enable local run alerts") {
                if enabled {
                    enabled=false
                    RunNotifications.clear()
                    notice="Run alerts disabled."
                } else {
                    requesting=true
                    Task { @MainActor in
                        enabled=await RunNotifications.permission()
                        requesting=false
                        notice=enabled ? "Alerts enabled for this open run screen." :
                            "Notification permission unavailable. Run updates remain visible here."
                    }
                }
            }.disabled(requesting)
            Text("Optional device-only alerts for runs followed on this screen. No private content or background notifications.")
                .font(.caption)
            if !notice.isEmpty { Text(notice).font(.caption) }
        }
    }
}
