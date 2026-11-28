import SwiftUI

/// ServerStatus card: CPU / memory gauges, disk bar, OpenMausBot connection
/// dot, uptime and DB latency — everything from `ServerStatus` (overview +
/// live `presence` frames).
struct ServerStatusCard: View {
    let status: ServerStatus
    var connection: WebSocketClient.State = .connected

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            HStack(spacing: 18) {
                Gauge(
                    value: (status.cpu?.percent ?? 0) / 100,
                    label: "CPU",
                    tint: gaugeTint(status.cpu?.percent)
                )
                Gauge(
                    value: (status.memory?.percent ?? 0) / 100,
                    label: "RAM",
                    tint: gaugeTint(status.memory?.percent)
                )
                VStack(alignment: .leading, spacing: 6) {
                    metric(icon: "clock", text: "Uptime \(Fmt.uptime(status.backend?.uptimeSec))")
                    metric(
                        icon: "internaldrive",
                        text: "Disk \(Fmt.percent(status.disk?.percent)) · \(Fmt.gigabytes(status.disk?.usedGb))/\(Fmt.gigabytes(status.disk?.totalGb))"
                    )
                    metric(
                        icon: "cylinder.split.1x2",
                        text: status.db?.ok == true
                            ? "DB ok · \(Fmt.ms(status.db?.latencyMs))"
                            : "DB down"
                    )
                    if let memory = status.memory {
                        metric(icon: "memorychip", text: "\(Fmt.megabytes(memory.usedMb)) / \(Fmt.megabytes(memory.totalMb))")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let error = status.omb?.error, !error.isEmpty {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(Theme.caption())
                    .foregroundStyle(Theme.amber)
            }
        }
        .padding(16)
        .cardStyle()
    }

    private var header: some View {
        HStack {
            HStack(spacing: 7) {
                StatusDot(status: ombStatus)
                Text("Server")
                    .font(Theme.headline())
                    .foregroundStyle(Theme.textPrimary)
            }
            Spacer()
            Text("v\(status.backend?.version ?? "?")")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.textTertiary)
        }
    }

    private var ombStatus: StatusDot.Status {
        guard status.backend != nil else { return .offline }
        return status.omb?.connected == true ? .online : .warning
    }

    private func gaugeTint(_ percent: Double?) -> Color {
        guard let percent else { return Theme.gray }
        if percent >= 90 { return Theme.danger }
        if percent >= 70 { return Theme.amber }
        return Theme.accent
    }

    private func metric(icon: String, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
                .frame(width: 14)
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
    }
}
