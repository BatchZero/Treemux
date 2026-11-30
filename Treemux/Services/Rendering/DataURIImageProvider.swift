import SwiftUI
import MarkdownUI

/// Decodes ONLY `data:` image URIs. Returns nil for remote/file/malformed URLs —
/// this is the mandatory SSRF/tracking mitigation for untrusted markdown (spec §6).
enum DataURIImage {
    private static let schemePrefix = "data:image/"

    /// Decoded images per URI. MarkdownUI asks for every image again whenever
    /// its Markdown subtree is rebuilt (each document revision), and decoding
    /// is base64 plus bitmap parsing on the main thread; `NSCache` keeps the
    /// repeated asks free and stays within `costLimit` bytes.
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        cache.totalCostLimit = 128 * 1024 * 1024
        return cache
    }()

    static func decode(_ url: URL?) -> NSImage? {
        guard let url, url.scheme == "data" else { return nil }
        let raw = url.absoluteString
        // Reject non-image data URIs (e.g., data:application/pdf, data:text/html).
        // Only the scheme prefix is case-folded: the payload can be megabytes.
        guard raw.prefix(schemePrefix.count).lowercased().hasPrefix(schemePrefix) else { return nil }
        guard let commaIndex = raw.firstIndex(of: ","),
              raw[..<commaIndex].contains(";base64") else { return nil }
        if let cached = cache.object(forKey: raw as NSString) {
            return cached
        }
        guard let data = Data(base64Encoded: String(raw[raw.index(after: commaIndex)...])),
              let image = NSImage(data: data) else { return nil }
        cache.setObject(image, forKey: raw as NSString, cost: decodedCost(of: image))
        return image
    }

    /// Rough decoded size (RGBA bytes) used as the cache cost.
    private static func decodedCost(of image: NSImage) -> Int {
        let pixels = image.size.width * image.size.height
        guard pixels.isFinite, pixels > 0 else { return 0 }
        return Int((pixels * 4).rounded(.up))
    }
}

/// MarkdownUI image provider that renders only `data:` images and blocks everything else.
/// No network request is ever made — non-data URLs return EmptyView immediately.
struct DataURIImageProvider: ImageProvider {
    @ViewBuilder
    func makeImage(url: URL?) -> some View {
        if let image = DataURIImage.decode(url) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
        } else {
            // Remote/file/unknown image: render nothing (no network request is ever made).
            EmptyView()
        }
    }
}
