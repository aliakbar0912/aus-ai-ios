import UIKit

/// Centralized haptic feedback. Cheap to call; generators are prepared lazily
/// and kept short-lived.
enum Haptics {
    private static let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private static let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private static let notification = UINotificationFeedbackGenerator()

    static func prepare() {
        lightImpact.prepare()
        mediumImpact.prepare()
    }

    /// Fired when a chat message is sent.
    static func send() {
        mediumImpact.impactOccurred(intensity: 0.9)
    }

    static func tap() {
        lightImpact.impactOccurred()
    }

    static func success() {
        notification.notificationOccurred(.success)
    }

    static func warning() {
        notification.notificationOccurred(.warning)
    }

    static func error() {
        notification.notificationOccurred(.error)
    }
}
