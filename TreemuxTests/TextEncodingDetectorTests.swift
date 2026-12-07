//
//  TextEncodingDetectorTests.swift
//  TreemuxTests

import XCTest
@testable import Treemux

final class TextEncodingDetectorTests: XCTestCase {
    func test_decodesUTF8AndDisplayName() {
        let data = "Hello 世界".data(using: .utf8)!
        let decoded = TextEncodingDetector.decode(data)
        XCTAssertEqual(decoded.text, "Hello 世界")
        XCTAssertEqual(decoded.encoding, .utf8)
        XCTAssertEqual(TextEncodingDetector.displayName(for: decoded.encoding), "UTF-8")
    }

    func test_decodesGB18030AndDisplaysGB18030() {
        let sample = "你好，卡皮巴拉"
        let data = sample.data(using: TextEncodingDetector.gb18030)!
        let decoded = TextEncodingDetector.decode(data)
        XCTAssertEqual(decoded.text, sample)
        XCTAssertEqual(decoded.encoding, TextEncodingDetector.gb18030)
        XCTAssertEqual(TextEncodingDetector.displayName(for: decoded.encoding), "GB18030")
    }

    func test_decodesUTF16LEWithBOM() {
        var data = Data([0xFF, 0xFE])
        data.append("Hi".data(using: .utf16LittleEndian)!)
        let decoded = TextEncodingDetector.decode(data)
        XCTAssertEqual(decoded.text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}")), "Hi")
        XCTAssertEqual(decoded.encoding, .utf16LittleEndian)
        XCTAssertEqual(TextEncodingDetector.displayName(for: decoded.encoding), "UTF-16 LE")
    }

    func test_decodesUTF16BEWithBOM() {
        var data = Data([0xFE, 0xFF])
        data.append("Hi".data(using: .utf16BigEndian)!)
        let decoded = TextEncodingDetector.decode(data)
        XCTAssertEqual(decoded.text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}")), "Hi")
        XCTAssertEqual(decoded.encoding, .utf16BigEndian)
        XCTAssertEqual(TextEncodingDetector.displayName(for: decoded.encoding), "UTF-16 BE")
    }
}
