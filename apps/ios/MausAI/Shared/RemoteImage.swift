import SwiftUI
import UIKit

/// Shared pipeline for images served behind bearer auth (agent avatars and
/// conversation attachments are auth-scoped per the contract). AppStateStore
/// installs the current client on sign-in / boot.
enum AuthImagePipeline {
    static let cache: NSCache<NSURL, NSData> = {
        let cache = NSCache<NSURL, NSData>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    static var api: APIClient?
}

/// Image view that downloads through `APIClient.downloadData(from:)` so the
/// Authorization header is attached for same-origin URLs.
struct AuthRemoteImage: View {
    let url: URL
    var name: String?
    var colorHex: String?

    @State private var data: Data?
    @State private var failed = false
    @State private var loadTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Circle().fill(Fmt.hexColor(colorHex) ?? Fmt.color(forName: name))
            if let data, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if failed {
                Text(Fmt.initials(name))
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.95))
            } else {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white.opacity(0.8))
            }
        }
        .onAppear { loadIfNeeded() }
        .onDisappear { loadTask?.cancel() }
    }

    private func loadIfNeeded() {
        if let cached = AuthImagePipeline.cache.object(forKey: url as NSURL) {
            data = cached as Data
            return
        }
        guard loadTask == nil else { return }
        loadTask = Task {
            guard let api = AuthImagePipeline.api else {
                failed = true
                return
            }
            do {
                let fetched = try await api.downloadData(from: url)
                AuthImagePipeline.cache.setObject(fetched as NSData, forKey: url as NSURL, cost: fetched.count)
                if !Task.isCancelled {
                    data = fetched
                }
            } catch {
                if !Task.isCancelled {
                    failed = true
                }
            }
        }
    }
}

/// Rectangle-fitting variant used for chat attachments (non-circular).
struct AuthAttachmentImage: View {
    let url: URL

    @State private var data: Data?
    @State private var failed = false
    @State private var loadTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Rectangle().fill(Theme.surfaceAlt)
            if let data, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if failed {
                Image(systemName: "photo")
                    .foregroundStyle(Theme.textTertiary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .onAppear { loadIfNeeded() }
        .onDisappear { loadTask?.cancel() }
    }

    private func loadIfNeeded() {
        if let cached = AuthImagePipeline.cache.object(forKey: url as NSURL) {
            data = cached as Data
            return
        }
        guard loadTask == nil else { return }
        loadTask = Task {
            guard let api = AuthImagePipeline.api else {
                failed = true
                return
            }
            do {
                let fetched = try await api.downloadData(from: url)
                AuthImagePipeline.cache.setObject(fetched as NSData, forKey: url as NSURL, cost: fetched.count)
                if !Task.isCancelled {
                    data = fetched
                }
            } catch {
                if !Task.isCancelled {
                    failed = true
                }
            }
        }
    }
}
