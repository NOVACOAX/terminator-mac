import Foundation
import Testing
@testable import TerminatorKit

@Suite struct OrderedJSONTests {
    @Test func roundTripPreservesKeyOrderAndUnknownKeys() throws {
        let url = try #require(Bundle.module.url(
            forResource: "claude-settings-realistic", withExtension: "json", subdirectory: "Fixtures"))
        let original = try Data(contentsOf: url)
        let parsed = try JSONValue.parse(original)
        let once = parsed.serialized()
        #expect(String(decoding: once, as: UTF8.self) + "\n" == String(decoding: original, as: UTF8.self))
        let twice = try JSONValue.parse(once).serialized()
        #expect(once == twice)

        #expect(parsed.objectPairs?.map(\.0).prefix(4) == ["env", "permissions", "hooks", "model"])
        #expect(parsed["temperature"] == .number("1.0"))
        #expect(parsed["largeNumber"] == .number("12345678901234567890"))
        #expect(parsed["exponent"] == .number("1.5e-3"))
        #expect(parsed["nothing"] == JSONValue.null)
        #expect(parsed["env"]?["GREETING"]?.stringValue == "café ✓ — naïve \"quoted\" \\ path\ttab")
    }

    @Test func escapesAndEdgeCases() throws {
        let text = #"{"a":"é😀\u0001\/","b":[],"c":{},"d":[1,{"e":false}],"a":2}"#
        let v = try JSONValue.parse(Data(text.utf8))
        #expect(v.objectPairs?.count == 5)  // duplicate keys are kept
        #expect(v["a"]?.stringValue == "é😀\u{01}/")
        #expect(String(decoding: v.serialized(indent: 0), as: UTF8.self)
            == #"{"a":"é😀\u0001/","b":[],"c":{},"d":[1,{"e":false}],"a":2}"#)
        #expect(throws: JSONParseError.self) { try JSONValue.parse(Data("{\"a\":1,}".utf8)) }
        #expect(throws: JSONParseError.self) { try JSONValue.parse(Data("[01]".utf8)) }
        #expect(throws: JSONParseError.self) { try JSONValue.parse(Data("{} x".utf8)) }
    }
}
