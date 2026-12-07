import Foundation

/// Detects text encoding by attempting UTF-16 BOM → UTF-8 → GB18030 → Latin-1 in order.
/// Pure function, safe on any thread; `loadText` runs it off the main
/// actor so multi-MB files don't stall the UI.
enum TextEncodingDetector {
    /// GB18030 (superset of GBK) for legacy Chinese source files.
    static let gb18030 = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
    )

    static func decode(_ data: Data) -> (text: String, encoding: String.Encoding) {
        if data.count >= 2 {
            let b0 = data[data.startIndex]
            let b1 = data[data.startIndex + 1]
            if b0 == 0xFF && b1 == 0xFE, let s = String(data: data, encoding: .utf16LittleEndian) {
                return (s, .utf16LittleEndian)
            }
            if b0 == 0xFE && b1 == 0xFF, let s = String(data: data, encoding: .utf16BigEndian) {
                return (s, .utf16BigEndian)
            }
        }
        if let s = String(data: data, encoding: .utf8) { return (s, .utf8) }
        if let s = String(data: data, encoding: gb18030) { return (s, gb18030) }
        return (String(data: data, encoding: .isoLatin1) ?? "", .isoLatin1)
    }

    static func displayName(for encoding: String.Encoding) -> String {
        switch encoding {
        case .utf8: return "UTF-8"
        case gb18030: return "GB18030"
        case .utf16, .utf16LittleEndian: return "UTF-16 LE"
        case .utf16BigEndian: return "UTF-16 BE"
        case .isoLatin1: return "Latin-1"
        default: return String(localized: "Encoding", bundle: L10n.bundle)
        }
    }
}
