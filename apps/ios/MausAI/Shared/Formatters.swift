import SwiftUI

/// Formatting helpers. The MAUS contract uses epoch-milliseconds for all
/// timestamps, so every helper accepts `Double?` ms values.
enum Fmt {
    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        return f
    }()

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    static func date(ms: Double?) -> Date {
        Date(timeIntervalSince1970: (ms ?? 0) / 1000)
    }

    /// "now", "2m ago", "4h ago", "3d ago" — falls back to a short date for older items.
    static func relative(_ ms: Double?) -> String {
        guard let ms, ms > 0 else { return "—" }
        let date = Date(timeIntervalSince1970: ms / 1000)
        let interval = Date().timeIntervalSince(date)
        if interval < 45 { return "now" }
        if interval < 7 * 24 * 3600 { return relativeFormatter.localizedString(for: date, relativeTo: Date()) }
        return dayFormatter.string(from: date)
    }

    static func clockTime(_ ms: Double?) -> String {
        guard let ms, ms > 0 else { return "—" }
        return timeFormatter.string(from: Date(timeIntervalSince1970: ms / 1000))
    }

    static func shortDate(_ ms: Double?) -> String {
        guard let ms, ms > 0 else { return "—" }
        return dayFormatter.string(from: Date(timeIntervalSince1970: ms / 1000))
    }

    /// 0:00 / 12:34 / 1:02:03
    static func duration(_ seconds: Double?) -> String {
        guard let seconds, seconds > 0 else { return "0:00" }
        return clockInterval(seconds)
    }

    static func clockInterval(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }

    /// Uptime like "2d 4h" / "37m".
    static func uptime(_ seconds: Double?) -> String {
        guard let seconds, seconds > 0 else { return "—" }
        let d = Int(seconds) / 86400
        let h = (Int(seconds) % 86400) / 3600
        let m = (Int(seconds) % 3600) / 60
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        return "\(m)m"
    }

    static func megabytes(_ mb: Double?) -> String {
        guard let mb else { return "—" }
        if mb >= 1024 { return String(format: "%.1f GB", mb / 1024) }
        return String(format: "%.0f MB", mb)
    }

    static func gigabytes(_ gb: Double?) -> String {
        guard let gb else { return "—" }
        return String(format: "%.0f GB", gb)
    }

    static func percent(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.0f%%", value)
    }

    static func ms(_ latency: Double?) -> String {
        guard let latency else { return "—" }
        return String(format: "%.0f ms", latency)
    }

    /// First letters of up to two words, e.g. "Scout" → "SC", "Ops Bot" → "OB".
    static func initials(_ name: String?) -> String {
        let words = (name ?? "?")
            .split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "_" })
            .filter { !$0.isEmpty }
        if words.isEmpty { return "?" }
        if words.count == 1 {
            let w = words[0]
            return String(w.prefix(2)).uppercased()
        }
        return String(words[0].prefix(1) + words[1].prefix(1)).uppercased()
    }

    /// Parses "#RRGGBB", "RRGGBB", "#RRGGBBAA" or any non-hex string → nil.
    static func hexColor(_ raw: String?) -> Color? {
        guard var hex = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !hex.isEmpty else { return nil }
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6 || hex.count == 8, hex.allSatisfy({ $0.isHexDigit }) else { return nil }
        var value: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&value)
        let r, g, b, a: Double
        if hex.count == 8 {
            r = Double((value >> 24) & 0xFF) / 255
            g = Double((value >> 16) & 0xFF) / 255
            b = Double((value >> 8) & 0xFF) / 255
            a = Double(value & 0xFF) / 255
        } else {
            r = Double((value >> 16) & 0xFF) / 255
            g = Double((value >> 8) & 0xFF) / 255
            b = Double(value & 0xFF) / 255
            a = 1
        }
        return Color(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    /// Stable pseudo-random pick for agents without a color — avoids avatar flicker.
    static func color(forName name: String?) -> Color {
        let palette: [Color] = [
            Color(hex: "34D399"), Color(hex: "60A5FA"), Color(hex: "F472B6"),
            Color(hex: "F59E0B"), Color(hex: "A78BFA"), Color(hex: "22D3EE"),
            Color(hex: "FB7185"), Color(hex: "4ADE80"),
        ]
        let hash = abs((name ?? "maus").unicodeScalars.reduce(0) { $0 &+ Int($1.value) })
        return palette[hash % palette.count]
    }
}
