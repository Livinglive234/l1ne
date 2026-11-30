import SwiftUI

/// Only to receive the iPhone's ordinary push token (for the generic message, voicemail and missed-call alerts; see PushManager).
final class L1neAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task { @MainActor in PushManager.shared.onAlertToken(hex) }
    }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) { }          // no aps-environment entitlement yet, or no network: no alerts, calls are unaffected
}

@main
struct L1neApp: App {
    @UIApplicationDelegateAdaptor(L1neAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var phase
    @StateObject private var settings = AppSettings.shared

    init() { Compat.prepare(); DirectorySync.shared.registerBackground(); Task { @MainActor in PushManager.shared.start() } }

    var body: some Scene {
        WindowGroup {
            RootView()
                .onAppear { AppSettings.applyAppearance() }
                // calling back from the Phone app's Recents
                .onContinueUserActivity("INStartCallIntent") { PhoneAppCallBack.handle($0) }
                .onContinueUserActivity("INStartAudioCallIntent") { PhoneAppCallBack.handle($0) }
                .onChangeCompat(of: phase) { _, p in
                    switch p {
                    case .active: AppSettings.applyAppearance(); DirectorySync.shared.appBecameActive()
                    case .background: DirectorySync.shared.appWentToBackground()
                    default: break
                    }
                }
        }
    }
}
