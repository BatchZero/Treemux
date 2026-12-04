import CommonCrypto
import MarkdownUI
import SwiftUI

/// Decodes ONLY `data:` image URIs. Returns nil for remote/file/malformed URLs —
/// this is the mandatory SSRF/tracking mitigation for untrusted markdown (spec §6).
enum DataURIImage {
    private static let schemePrefix = "data:image/"

    /// Decoded images per URI digest. Keyed by SHA-256 + length instead of the
    /// raw multi-MB data URI string so `NSCache` does not retain megabytes of
    /// base64 strings as keys or hash megabytes on every cache lookup.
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
        let key = cacheKey(for: raw)
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let payloadStart = raw.index(after: commaIndex)
        guard let data = Data(base64Encoded: Data(raw[payloadStart...].utf8)),
              let image = NSImage(data: data) else { return nil }
        cache.setObject(image, forKey: key, cost: decodedCost(of: image))
        return image
    }

    private static func cacheKey(for raw: String) -> NSString {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        var copy = raw
        copy.withUTF8 { buf in
            _ = CC_SHA256(buf.baseAddress, CC_LONG(buf.count), &digest)
        }
        let hexChars = Array("0123456789abcdef".utf8)
        var out = [UInt8]()
        out.reserveCapacity(digest.count * 2 + 12)
        for byte in digest {
            out.append(hexChars[Int(byte >> 4)])
            out.append(hexChars[Int(byte & 0x0F)])
        }
        return "\(String(decoding: out, as: UTF8.self)):\(raw.utf8.count)" as NSString
    }

    /// Rough decoded size (RGBA pixel bytes) used as the cache cost.
    private static func decodedCost(of image: NSImage) -> Int {
        if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return rep.pixelsWide * rep.pixelsHigh * 4
        }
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
