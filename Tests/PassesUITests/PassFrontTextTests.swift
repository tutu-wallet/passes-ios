import PassesCore
import Testing

@testable import PassesUI

/// What the front draws of a long label or value, and how many fields one row holds.
@Suite("Pass front text")
struct PassFrontTextTests {
    @Test func textIsCutOnlyPastTheLimit() {
        let limit = FrontText.valueUnits
        let atLimit = String(repeating: "v", count: limit)
        #expect(FrontText.cut(atLimit, to: limit) == atLimit)
        let cut = FrontText.cut(atLimit + "v", to: limit)
        #expect(cut == "\u{2068}" + String(repeating: "v", count: limit - 1) + "\u{2069}\u{2026}")
    }

    @Test func aCutLeavesNoShorterNumberAndClosesIsolates() {
        let head = String(repeating: "v", count: 100)
        let digits = String(repeating: "1,234'567 ", count: 10)
        #expect(FrontText.cut(head + " " + digits, to: 128) == "\u{2068}" + head + "\u{2069}\u{2026}")
        let open = FrontText.cut("\u{2067}\u{2066}" + String(repeating: "v", count: 200), to: 128)
        #expect(open.hasSuffix("v\u{2069}\u{2069}\u{2069}\u{2026}"))
    }

    @Test func labelAndValueTakeTheirOwnLimits() {
        let long = String(repeating: "v", count: 600)
        let drawn = PassField(key: "k", label: long, value: long).onFront
        #expect(drawn.label == FrontText.cut(long, to: 128))
        #expect(drawn.value == FrontText.cut(long, to: 128))
    }

    @Test(arguments: [0, 8, 9, 256])
    func aRowHoldsEightFieldsAndNoneIsLeftOut(count: Int) {
        let fields = (0..<count).map { PassField(key: "\($0)", value: "v") }
        #expect(fields.rows.count == (count + 7) / 8)
        #expect(fields.rows.allSatisfy { $0.count <= 8 })
        #expect(fields.rows.flatMap { $0 } == fields)
    }
}
