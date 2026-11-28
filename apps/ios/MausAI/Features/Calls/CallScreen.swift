import SwiftUI

/// Full-screen voice call UI (WhatsApp/FaceTime style) for outgoing and
/// active calls. Driven entirely by `CallSession` state, which in turn is fed
/// by the MAUS WebSocket (call + call.transcript frames) and the audio engine.
struct CallScreen: View {
    @ObservedObject var session: CallSession
    @State private var pulse = false
    @State private var ring = false

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Theme.background, Theme.surfaceAlt.opacity(0.85), Theme.background],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 24) {
                HStack {
                    Text(session.call.mode == .bridge ? "MAUS voice" : "Live call")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.55))
                    Spacer()
                    if session.call.mode == .native {
                        Image(systemName: "waveform")
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 16)

                Spacer()

                ZStack {
                    Circle()
                        .stroke(
                            LinearGradient(colors: [Theme.accent.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom),
                            lineWidth: 2
                        )
                        .frame(width: pulse ? 180 : 226, height: pulse ? 180 : 226)
                        .opacity(pulse ? 0.15 : 0.55)
                        .animation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true), value: pulse)

                    Avatar(url: session.call.agentAvatarUrl, colorHex: nil, name: session.call.agentName ?? "Agent", size: 132)
                }
                .onAppear { pulse = true }

                VStack(spacing: 8) {
                    Text(session.call.agentName ?? "Agent")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                    Text(statusText)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.6))
                }

                if session.call.mode == .bridge {
                    WaveformView(bars: session.bars)
                        .frame(height: 36)
                        .padding(.horizontal, 60)
                } else {
                    Text("The agent narrates its work and asks for approvals out loud.")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.45))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 48)
                }

                if let line = session.transcript.last, let text = line.text, !text.isEmpty {
                    Text(text)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 44)
                        .padding(.vertical, 10)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                }

                Spacer()

                HStack(spacing: 48) {
                    CallControlButton(
                        systemName: session.muted ? "mic.slash.fill" : "mic.fill",
                        label: session.muted ? "Unmute" : "Mute",
                        active: session.muted
                    ) {
                        session.setMuted(!session.muted)
                    }

                    CallControlButton(
                        systemName: session.speakerOn ? "hifispeaker.2.fill" : "hifispeaker",
                        label: "Speaker",
                        active: session.speakerOn
                    ) {
                        session.toggleSpeaker()
                    }

                    CallControlButton(systemName: "phone.down.fill", label: "End", tint: Theme.danger, size: 74) {
                        Task { await session.center?.hangUp(callId: session.id, reason: "client_hangup") }
                    }
                }
                .padding(.bottom, 48)
            }
        }
        .preferredColorScheme(.dark)
    }

    private var statusText: String {
        switch session.state {
        case .ringing:
            return session.call.direction == .incoming ? "Incoming call" : "Calling…"
        case .connecting:
            return "Connecting…"
        case .active:
            return Fmt.clockInterval(session.elapsed)
        case .ended:
            return session.statusLine.isEmpty ? "Call ended" : session.statusLine
        }
    }
}

/// Incoming call overlay (presented by CallCenter when a VoIP push or a WS
/// `call` frame arrives while the app is in the foreground). CallKit handles
/// the system ring; this is the in-app rich UI with Accept / Decline.
struct IncomingCallView: View {
    let call: Call
    let onAccept: () -> Void
    let onDecline: () -> Void
    @State private var ring = false

    var body: some View {
        ZStack {
            LinearGradient(colors: [Theme.background, Theme.surfaceAlt.opacity(0.9)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            VStack(spacing: 22) {
                Text("MAUS AI voice call")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.top, 48)

                Avatar(url: call.agentAvatarUrl, colorHex: nil, name: call.agentName ?? "Agent", size: 120)
                    .scaleEffect(ring ? 1.06 : 1.0)
                    .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: ring)

                VStack(spacing: 6) {
                    Text(call.agentName ?? "Agent")
                        .font(.title.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("wants to talk to you")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.6))
                }

                Spacer()

                HStack {
                    VStack(spacing: 8) {
                        Button {
                            Haptics.tap()
                            onDecline()
                        } label: {
                            Image(systemName: "phone.down.fill")
                                .font(.system(size: 26, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 76, height: 76)
                                .background(Circle().fill(Theme.danger))
                        }
                        Text("Decline")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    Spacer()
                    VStack(spacing: 8) {
                        Button {
                            Haptics.tap()
                            onAccept()
                        } label: {
                            Image(systemName: "phone.fill")
                                .font(.system(size: 26, weight: .semibold))
                                .foregroundStyle(Theme.background)
                                .frame(width: 76, height: 76)
                                .background(Circle().fill(Theme.accent))
                        }
                        Text("Accept")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
                .padding(.horizontal, 56)
                .padding(.bottom, 64)
            }
        }
        .onAppear { ring = true }
        .preferredColorScheme(.dark)
    }
}

/// Animated audio waveform (bridge mode): driven by the live `bars` samples
/// the CallSession publishes from mic/remote audio energy.
struct WaveformView: View {
    let bars: [Double]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(bars.indices, id: \.self) { i in
                let v = max(0.05, min(1.0, bars[i]))
                Capsule()
                    .fill(Theme.accent.opacity(0.35 + v * 0.6))
                    .frame(width: 4, height: 6 + v * 44)
                    .animation(.easeOut(duration: 0.12), value: v)
            }
        }
    }
}

struct CallControlButton: View {
    let systemName: String
    let label: String
    var tint: Color = .white
    var active = false
    var size: CGFloat = 60
    let action: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Button {
                Haptics.tap()
                action()
            } label: {
                Image(systemName: systemName)
                    .font(.system(size: size * 0.36, weight: .semibold))
                    .foregroundStyle(active ? Theme.background : tint)
                    .frame(width: size, height: size)
                    .background(Circle().fill(active ? tint.opacity(0.9) : .white.opacity(0.14)))
            }
            Text(label)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.6))
        }
    }
}
