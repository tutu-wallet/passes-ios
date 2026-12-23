import Foundation
import Testing

@testable import PassesUI

@Suite("Field link scan limits")
struct PassTextMarkRunTests {
    @Test func aLongMarkRunYieldsNoLink() {
        let source = SourceField(fieldKey: "k", fieldLabel: nil, organizationName: "Org")
        var marks = String.UnicodeScalarView()
        for index in 0..<200_000 { marks.append(index < 100_000 ? "\u{0301}" : "\u{0316}") }
        let value = "https://example.com/" + String(marks)
        let spans: [LinkSpan]
        let start = threadCPUMilliseconds()
        spans = FieldLinkScanner.scan(value, source: source)
        let cpu = threadCPUMilliseconds() - start
        #expect(spans.isEmpty)
        #expect(cpu < 3000, "cpu=\(cpu)ms")
        #expect(FieldLinkScanner.scan("https://example.com/cafe\u{0301}", source: source).count == 1)
    }

    @Test func aValueYieldsAtMostSixtyFourLinks() {
        let source = SourceField(fieldKey: "k", fieldLabel: nil, organizationName: "Org")
        let text = { (count: Int) in String(repeating: "http://a.example ", count: count) }
        #expect(FieldLinkScanner.scan(text(64), source: source).count == 64)
        let spans = FieldLinkScanner.scan(text(65), source: source)
        #expect(spans.count == 64)
        #expect(spans.last?.start == 63 * 17)
    }

    @Test(arguments: [
        "https://bank.example\u{2026}", "https://bank.ex\u{2026}ample", "me@bank.example\u{2026}",
        "call +1 555 123 4567\u{2026}", "me@bank.example.co.u\u{2026}", "+1 555 123 4567,89\u{2026}",
    ])
    func aMatchWithAnEllipsisIsNoLink(value: String) {
        let source = SourceField(fieldKey: "k", fieldLabel: nil, organizationName: "Org")
        #expect(FieldLinkScanner.scan(value, source: source).isEmpty)
    }

    @Test func anAddressPartedFromAnEllipsisStaysALink() {
        let source = SourceField(fieldKey: "k", fieldLabel: nil, organizationName: "Org")
        let spans = FieldLinkScanner.scan("me@bank.example then\u{2026}", source: source)
        #expect(spans.count == 1)
    }
}
