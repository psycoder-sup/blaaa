import Foundation
import XCTest
@testable import OptionTalkCore

final class UserDictionaryTests: XCTestCase {
    func testParticlesUnicodeSpansAndExactCase() {
        let blaaa = DictionaryEntry(spelling: "Blaaa", aliases: ["블라", "블라아"])
        let orca = DictionaryEntry(spelling: "Orca👩🏽‍💻", aliases: ["올카"])
        let index = DictionaryIndex(entries: [blaaa, orca])
        let raw = "🚀 블라로, 올카에서\t블라아!\n블라인드 올카엔진 x올카 올카X _올카 올카_"
        let result = index.apply(to: raw)
        XCTAssertEqual(result.raw, raw)
        XCTAssertEqual(result.corrected, "🚀 Blaaa로, Orca👩🏽‍💻에서\tBlaaa!\n블라인드 올카엔진 x올카 올카X _올카 올카_")
        XCTAssertEqual(result.corrections.map(\.entryID), [blaaa.id, orca.id, blaaa.id])
        XCTAssertEqual(result.corrections.map { (raw as NSString).substring(with: $0.rawRange) }, ["블라", "올카", "블라아"])
        XCTAssertEqual(result.corrections.map { (result.corrected as NSString).substring(with: $0.correctedRange) }, ["Blaaa", "Orca👩🏽‍💻", "Blaaa"])
    }

    func testLeftmostLongestAliasDoesNotCascadeOrIgnoreCase() {
        let index = DictionaryIndex(entries: [
            .init(spelling: "Demo", aliases: ["데모"]),
            .init(spelling: "DKit", aliases: ["데모 킷", "데모에서"]),
            .init(spelling: "Another", aliases: ["Demo"])
        ])
        XCTAssertEqual(index.apply(to: "데모 킷 / 데모에서, 데모 demo, Demo").corrected, "DKit / DKit, Demo demo, Another")
        XCTAssertEqual(index.apply(to: "x데모 / 데모10 / 데모에서부터도").corrections.count, 0)
    }

    func testCanonicalAliasAndExactReplacementRepresentation() {
        let index = DictionaryIndex(entries: [.init(spelling: "é", aliases: ["e\u{301}"])])
        let result = index.apply(to: "e\u{301} é")
        XCTAssertEqual(Array(result.corrected.utf8), Array("é é".utf8))
        XCTAssertEqual(result.corrections.first?.rawRange, NSRange(location: 0, length: 2))
        XCTAssertEqual(result.corrections.count, 1)
    }
}
