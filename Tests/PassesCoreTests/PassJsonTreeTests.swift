import Foundation
import Testing

@testable import PassesCore

/// Field values come from a second tree; it has to match the first one.
@Suite("Pass JSON trees")
struct PassJsonTreeTests {
    private let field: [String: Any] = ["key": "k", "value": NSNumber(value: 1)]
    private let text: [String: Any] = ["key": "k", "value": "1"]

    @Test func matchingTreesGiveTheFields() {
        #expect(parseFieldList([field], written: [text])?.map(\.value) == ["1"])
        #expect(parseFieldList(nil, written: nil) == [])
        #expect(parseFieldList("x", written: "x") == [])
    }

    @Test func treesThatDisagreeInShapeRefuseTheList() {
        #expect(parseFieldList([field], written: nil) == nil)
        #expect(parseFieldList(nil, written: [text]) == nil)
        #expect(parseFieldList([field], written: [text, text]) == nil)
        #expect(parseFieldList([field], written: ["x"]) == nil)
        #expect(parseFieldList([field], written: [["key": "k"]]) == nil)
        #expect(parseFieldList([field], written: [["key": "k", "value": NSNumber(value: 1)]]) == nil)
        #expect(parseFieldList([["key": "k"]], written: [["key": "k", "value": "1"]]) == nil)
    }

    /// Swift takes U+212A, U+037E and U+1FEF for `K`, `;` and a backtick and `NSString` does not, so a
    /// key holding one of those three could name different entries in the two.
    @Test func noKeyTheDecoderReadsHasACanonicalEquivalent() throws {
        let internalDirectory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/PassesCore/Internal")
        let source = try ["PassJsonDecoder.swift", "FieldValueStyleJson.swift"]
            .map { try String(contentsOf: internalDirectory.appendingPathComponent($0), encoding: .utf8) }
            .joined()
        let pattern = try Regex(#"let field\w+ = "([^"]+)"|\("(\w+)", \.\w+\),"#)
        let keys = source.matches(of: pattern).compactMap { $0.output[1].substring ?? $0.output[2].substring }
        #expect(keys.count >= 35)
        #expect(keys.contains("boardingPass"))
        #expect(keys.allSatisfy { !$0.contains { "K;`".contains($0) } })
        // Every key is read through one of those names.
        let reads = try Regex(#"(stringField|booleanField)\(\w+, "|(root|node|obj|written)\[""#)
        #expect(source.firstMatch(of: reads) == nil)
    }
}
