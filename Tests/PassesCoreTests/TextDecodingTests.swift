import Testing

@testable import PassesCore

@Suite("decodeText")
struct TextDecodingTests {
    @Test func utf32SurrogatePairReadsAsOneCharacter() {
        let bytes: [UInt8] = [0, 0, 0xFE, 0xFF, 0, 0, 0xD8, 0x3C, 0, 0, 0xDF, 0xAB]
        #expect(decodeText(bytes) == "\u{1F3AB}")
    }

    @Test func sniffedUtf16ThatFailsStrictDecodeFallsBackToUtf8() {
        // Read as UTF-16LE the 0xDC61 unit is a lone low surrogate; as UTF-8 the bytes are valid.
        let bytes: [UInt8] = [0x61, 0x00, 0x61, 0x00, 0x61, 0xDC, 0x80, 0x00]
        #expect(decodeText(bytes) == "a\u{0}a\u{0}a\u{700}\u{0}")
    }

    @Test func bomlessUtf16IsReadByItsNulPattern() {
        #expect(decodeText([0x61, 0x00, 0x62, 0x00]) == "ab")
        #expect(decodeText([0x00, 0x61, 0x00, 0x62]) == "ab")
        #expect(decodeText([]) == "")
    }

    @Test func theMarkIsNotPartOfTheText() {
        #expect(decodeText([0xEF, 0xBB, 0xBF, 0x61]) == "a")
        #expect(decodeText([0xFF, 0xFE, 0x61, 0x00]) == "a")
        #expect(decodeText([0xFF, 0xFE, 0, 0, 0x61, 0, 0, 0]) == "a")
    }

    @Test func nulsAtBothParitiesStayUtf8() {
        #expect(decodeText([0x61, 0, 0, 0, 0x62, 0, 0, 0]) == "a\u{0}\u{0}\u{0}b\u{0}\u{0}\u{0}")
    }
}
