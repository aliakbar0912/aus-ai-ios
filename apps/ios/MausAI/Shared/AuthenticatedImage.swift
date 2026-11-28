import SwiftUI
import UIKit

// MARK: - Shimmer placeholder

/// Animated light band sweeping across a surface — used while auth-scoped
/// images download (attachments, agent imagery, markdown images).
struct ShimmerOverlay: View {
    @State private var phase: CGFloat = -1.2

    var body: some View {
        GeometryReader { proxy in
            LinearGradient(
                colors: [.clear, Color.white.opacity(0.22), .clear],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            .frame(width: max(proxy.size.width * 0.6, 60))
            .offset(x: phase * max(proxy.size.width, 1))
            .onAppear {
                withAnimation(.linear(duration: 1.15).repeatForever(autoreverses: false)) {
                    phase = 1.8
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Rectangular shimmer box used as the loading placeholder.
struct ShimmerPlaceholder: View {
    var cornerRadius: CGFloat = 12

    var body: some View {
        Rectangle()
            .fill(Theme.surfaceAlt)
            .overlay(ShimmerOverlay())
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

extension View {
    /// Sweeps a shimmer band over the view's current shape.
    func shimmer() -> some View {
        overlay(ShimmerOverlay())
    }
}

// MARK: - AuthenticatedImage

/// Rectangular image loaded through the shared bearer-auth pipeline
/// (`AuthImagePipeline` → `APIClient.downloadData`). Same-origin URLs get the
/// `Authorization` header automatically; external URLs are fetched anonymously.
/// Results are memoized in the shared `NSCache`.
struct AuthenticatedImage: View {
    let url: URL
    var cornerRadius: CGFloat = 12

    @State private var image: UIImage?
    @State private var failed = false
    @State private var loadTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if failed {
                VStack(spacing: 6) {
                    Image(systemName: "photo")
                        .font(.system(size: 20, weight: .light))
                    Text("Unavailable")
                        .font(Theme.caption())
                }
                .foregroundStyle(Theme.textTertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.surfaceAlt)
            } else {
                ShimmerPlaceholder(cornerRadius: 0)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onAppear { loadIfNeeded() }
        .onDisappear { loadTask?.cancel() }
    }

    private func loadIfNeeded() {
        if let cached = AuthImagePipeline.cache.object(forKey: url as NSURL),
           let decoded = UIImage(data: cached as Data) {
            image = decoded
            return
        }
        guard loadTask == nil else { return }
        loadTask = Task {
            guard let api = AuthImagePipeline.api else {
                failed = true
                return
            }
            do {
                let data = try await api.downloadData(from: url)
                AuthImagePipeline.cache.setObject(data as NSData, forKey: url as NSURL, cost: data.count)
                if !Task.isCancelled, let decoded = UIImage(data: data) {
                    image = decoded
                } else if !Task.isCancelled {
                    failed = true
                }
            } catch {
                if !Task.isCancelled {
                    failed = true
                }
            }
        }
    }
}
