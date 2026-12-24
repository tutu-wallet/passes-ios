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

    @Test func aFieldIsDrawnCutAndReadWhole() {
        let long = String(repeating: "v", count: 600)
        let context = FieldValueContext(
            locale: PassLocale("en"), timeZone: .gmt, nowEpochMillis: 0)
        let field = FaceField(
            PassField(key: "k", label: long, value: long), strings: .empty, context: context, units: 128)
        #expect(field.label == FrontText.cut(long, to: 128))
        #expect(field.value == FrontText.cut(long, to: 128))
        #expect(field.speech.label == long && field.speech.value == long)
        let unlabelled = FaceField(
            PassField(key: "k", value: "v"), strings: .empty, context: context, units: 128)
        #expect(unlabelled.speech.label == "v" && unlabelled.speech.value.isEmpty)
    }

    @Test(arguments: [0, 4, 5, 256])
    func aRowHoldsFourFieldsAndNoneIsLeftOut(count: Int) {
        let fields = (0..<count).map { PassField(key: "\($0)", value: "v") }
        let rows = fields.rows(of: FrontText.fieldsPerRow)
        #expect(rows.count == (count + 3) / 4)
        #expect(rows.allSatisfy { $0.count <= 4 })
        #expect(rows.flatMap { $0 } == fields)
    }
}
