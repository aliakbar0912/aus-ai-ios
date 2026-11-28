import SwiftUI

/// Lightweight placeholder layout used while the first page of a screen loads.
struct MausLoadingSkeleton: View {
    var rows: Int = 4
    var showsDashboardCards: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
                if showsDashboardCards {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Theme.surface)
                        .frame(height: 112)
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Theme.surface)
                            .frame(height: 82)
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Theme.surface)
                            .frame(height: 82)
                    }
                }
                ForEach(0..<rows, id: \.self) { _ in
                    HStack(spacing: 12) {
                        Circle()
                            .fill(Theme.surfaceAlt)
                            .frame(width: 46, height: 46)
                        VStack(alignment: .leading, spacing: 8) {
                            RoundedRectangle(cornerRadius: 5)
                                .fill(Theme.surface)
                                .frame(width: 150, height: 12)
                            RoundedRectangle(cornerRadius: 5)
                                .fill(Theme.surface)
                                .frame(width: 220, height: 9)
                            RoundedRectangle(cornerRadius: 5)
                                .fill(Theme.surface)
                                .frame(width: 110, height: 8)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .background(Theme.surface.opacity(0.45), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.background.ignoresSafeArea())
        .accessibilityLabel("Loading")
    }
}
