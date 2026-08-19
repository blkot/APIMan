import AppKit
import SwiftUI

/// Platform logo. Loads `Icons/<slug>.png` from the app bundle (see
/// Icons/README.md); falls back to a brand-colored letter avatar when no
/// icon file exists (covers custom platforms out of the box).
struct PlatformIcon: View {
    let platform: String
    var size: CGFloat = 16

    var body: some View {
        if let image = Self.loadedImage(platform: platform) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            letterAvatar
        }
    }

    private var letterAvatar: some View {
        ZStack {
            Circle()
                .fill(PlatformProvider.brandColor(for: platform))
            Text(firstLetter)
                .font(.system(size: size * 0.55, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .accessibilityLabel(platform)
    }

    private var firstLetter: String {
        let trimmed = platform.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first else { return "?" }
        return String(first).uppercased()
    }

    // MARK: - Bundle loading (cached; called on the main thread only)

    private static var cache: [String: NSImage] = [:]

    private static func loadedImage(platform: String) -> NSImage? {
        let slug = PlatformProvider.slug(for: platform)
        guard !slug.isEmpty else { return nil }
        if let cached = cache[slug] { return cached }
        guard let url = Bundle.module.url(forResource: slug, withExtension: "png", subdirectory: "Icons"),
              let image = NSImage(contentsOf: url) else {
            return nil
        }
        cache[slug] = image
        return image
    }
}
