import Foundation
import UIKit
import UserNotifications

/// UNUserNotificationCenter + APNs alert-token registration.
///
/// Token → backend sync happens through `syncClosure`, which AppStateStore
/// installs on sign-in (it carries the bearer token + user's kind preferences).
final class PushManager: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = PushManager()

    private(set) var apnsToken: String?
    /// Set by VoIPManager when PushKit issues its token.
    var voipToken: String?

    /// Installed by AppStateStore: performs POST /api/devices/me/push with the
    /// current tokens + kinds from AppSettings.
    var syncClosure: (() async -> Void)?

    /// Installed by AppStateStore: routes a notification tap (deep link).
    var openHandler: (([String: Any]) -> Void)?

    private var authorizationRequested = false

    // MARK: - Setup

    func configure() {
        UNUserNotificationCenter.current().delegate = self
    }

    /// Requests authorization on first run, then registers for APNs.
    @discardableResult
    func requestAuthorizationAndRegister() async -> Bool {
        guard !authorizationRequested else { return true }
        authorizationRequested = true
        let center = UNUserNotificationCenter.current()
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            guard granted else { return false }
        } catch {
            return false
        }
        await MainActor.run {
            UIApplication.shared.registerForRemoteNotifications()
        }
        VoIPManager.shared.register()
        return true
    }

    /// Called from AppDelegate.didRegisterForRemoteNotifications.
    func handleApnsTokenData(_ data: Data) {
        let token = data.map { String(format: "%02x", $0) }.joined()
        apnsToken = token
        Task { [syncClosure] in
            await syncClosure?()
        }
    }

    func handleRegistrationFailure(_ error: Error) {
        // Common on simulator; surfaced through Settings → push status.
        apnsToken = nil
    }

    // MARK: - Environment detection

    /// APNs environment for `POST /api/devices/me/push`. Uses the receipt path
    /// heuristic with a DEBUG fallback for the simulator.
    static var apnsEnvironment: String {
        #if targetEnvironment(simulator)
        return "sandbox"
        #else
        #if DEBUG
        return "sandbox"
        #else
        if let receipt = Bundle.main.appStoreReceiptURL?.lastPathComponent, receipt == "sandboxReceipt" {
            return "sandbox"
        }
        return "production"
        #endif
        #endif
    }

    // MARK: - Local notifications (WS fallback path)

    /// Schedules an immediate local notification for WS frames that arrive
    /// while the app is not active (e.g. notify/call frames before VoIP push).
    func scheduleLocalNotification(title: String, body: String?, userInfo: [String: Any]) {
        let content = UNMutableNotificationContent()
        content.title = title
        if let body { content.body = body }
        content.sound = .default
        content.userInfo = userInfo
        let request = UNNotificationRequest(
            identifier: "maus.ws.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        let handler = openHandler
        DispatchQueue.main.async {
            handler?(userInfo.reduce(into: [String: Any]()) { result, pair in result[String(describing: pair.key)] = pair.value })
        }
        completionHandler()
    }
}
