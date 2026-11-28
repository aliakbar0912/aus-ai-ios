import Foundation
import PushKit

/// PushKit VoIP registration + incoming-call push decoding.
///
/// Critical rule honored here: `reportNewIncomingCall` MUST be called from
/// within `pushRegistry(_:didReceiveIncomingPushWith:for:completion:)`. The
/// registry is configured on the main queue, so we decode the payload and hand
/// the call to CallCenter synchronously via `MainActor.assumeIsolated`.
final class VoIPManager: NSObject, PKPushRegistryDelegate {
    static let shared = VoIPManager()

    private(set) var voipToken: String?

    /// Set by PushManager/AppState to forward fresh tokens to the backend.
    var onVoipToken: ((String) -> Void)?

    private var registry: PKPushRegistry?

    func register() {
        let registry = self.registry ?? PKPushRegistry(queue: .main)
        self.registry = registry
        registry.delegate = self
        registry.desiredPushTypes = [PKPushType.voIP]
    }

    // MARK: - PKPushRegistryDelegate

    func pushRegistry(_ registry: PKPushRegistry, didUpdate credentials: PKPushCredentials, for type: PKPushType) {
        guard type == PKPushType.voIP else { return }
        let token = credentials.token.map { String(format: "%02x", $0) }.joined()
        voipToken = token
        PushManager.shared.voipToken = token
        onVoipToken?(token)
    }

    func pushRegistry(_ registry: PKPushRegistry, didInvalidateIncomingPushFor type: PKPushType, error: Error?) {
        // Token invalidated by the system (e.g. reinstall). Re-register so a
        // fresh token is issued on next foreground.
        register()
    }

    func pushRegistry(
        _ registry: PKPushRegistry,
        didReceiveIncomingPushWith payload: PKPushPayload,
        for type: PKPushType,
        completion: () -> Void
    ) {
        defer { completion() }
        guard type == PKPushType.voIP else { return }

        let call = Self.decodeCall(from: payload)
        // The CallKit report must happen inside this handler — we are already
        // on the main queue, so hop into the main actor synchronously.
        if MainThread.isMain {
            MainActor.assumeIsolated {
                CallCenterPushBridge.deliver(call)
            }
        } else {
            DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    CallCenterPushBridge.deliver(call)
                }
            }
        }
    }

    /// Payload contract: `{ "type": "call", "call": { ...Call } }`.
    /// If decoding fails we still MUST report a call to CallKit (iOS otherwise
    /// terminates the app for a unreported VoIP push) — we report a placeholder
    /// that is only dismissible.
    private static func decodeCall(from payload: PKPushPayload) -> Call {
        if let decoded = try? JSONDecoder().decode(VoipPushEnvelope.self, from: (try? JSONSerialization.data(withJSONObject: payload.dictionaryPayload)) ?? Data()),
           let call = decoded.call {
            return call
        }
        return Call(
            id: UUID().uuidString,
            agentName: "MAUS",
            direction: .incoming,
            mode: .bridge,
            status: .ringing,
            startedAt: Date().timeIntervalSince1970 * 1000
        )
    }

    private struct VoipPushEnvelope: Decodable {
        let type: String?
        let call: Call?
    }
}

enum MainThread {
    static var isMain: Bool { Thread.isMainThread }
}

/// Indirection so VoIPManager (nonisolated) can reach the MainActor CallCenter
/// without holding a strong reference to AppStateStore.
enum CallCenterPushBridge {
    static weak var center: CallCenter?

    @MainActor
    static func deliver(_ call: Call) {
        center?.handleIncomingPush(call)
    }
}
