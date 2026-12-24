import Testing

@testable import PassesCore

/// Jamo, joiners, pictures, marks, prepending signs and flags, which attach by what stands before them.
private let atoms: [Unicode.Scalar] = [
    "a", " ", "\u{1100}", "\u{1161}", "\u{11A8}", "\u{200D}", "\u{1F469}", "\u{2764}", "\u{301}", "\u{600}",
    "\u{1F1E6}", "\u{E33}", "\u{1F3FD}", "\u{2026}",
]

private func once(_ scalars: [Unicode.Scalar]) -> (first: [Unicode.Scalar], second: [Unicode.Scalar]) {
    let first = TextBounds.shorteningRuns(String(String.UnicodeScalarView(scalars)))
    return (Array(first.unicodeScalars), Array(TextBounds.shorteningRuns(first).unicodeScalars))
}

@Suite("Shortening runs settles in one pass")
struct TextRunSettlingTests {
    @Test func aRunCutBetweenJamo() {
        let lead: Unicode.Scalar = "\u{1100}"
        let result = once(Array(repeating: lead, count: 32) + ["\u{1161}", lead])
        #expect(result.first == result.second)
    }

    @Test func aRunOfJoinersCutBetweenFlags() {
        let flag: Unicode.Scalar = "\u{1F1E6}"
        let joiners = Array(repeating: "\u{200D}" as Unicode.Scalar, count: 31)
        let result = once(Array(repeating: flag, count: 128) + joiners + [flag])
        #expect(result.first == result.second)
    }

    @Test(arguments: 0..<4)
    func generatedText(batch: Int) {
        var random = SeededGenerator(state: UInt64(batch))
        var failed: [Int] = []
        for index in 0..<150 {
            var scalars: [Unicode.Scalar] = []
            for _ in 0..<Int.random(in: 1...8, using: &random) {
                let atom = atoms[Int.random(in: 0..<atoms.count, using: &random)]
                let count = Bool.random(using: &random) ? 1 : [2, 29, 30, 31, 32, 129][index % 6]
                scalars += Array(repeating: atom, count: count)
            }
            let result = once(scalars)
            if result.first != result.second { failed.append(index) }
        }
        #expect(failed == [])
    }
}
