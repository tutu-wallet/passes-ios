import Foundation
import Testing

@testable import PassesCore

@Suite("ParserConfig")
struct ParserConfigTests {

    @Test func parserConfigDefaultsAreLenient() {
        let cfg = ParserConfig()
        #expect(cfg.acceptUnsignedArchives)
        #expect(cfg.acceptSelfSignedCertificates)
    }

    @Test func parserConfigStrictRejectsBoth() {
        #expect(!ParserConfig.strict.acceptUnsignedArchives)
        #expect(!ParserConfig.strict.acceptSelfSignedCertificates)
    }

    @Test func resourceLimitsAllResolveToPositiveValues() {
        let cfg = ParserConfig()
        for limit in ResourceLimit.allCases {
            #expect(limit.limitFrom(cfg) > 0, "\(limit) should resolve to a positive limit")
        }
    }

    @Test func defaultsMatchTheirNamedConstants() {
        let cfg = ParserConfig()
        #expect(cfg.maxArchiveBytes == ParserConfig.defaultMaxArchiveBytes)
        #expect(cfg.maxEntries == ParserConfig.defaultMaxEntries)
        #expect(cfg.maxEntryBytes == ParserConfig.defaultMaxEntryBytes)
        #expect(cfg.maxJsonDepth == ParserConfig.defaultMaxJsonDepth)
        #expect(cfg.maxJsonStringBytes == ParserConfig.defaultMaxJsonStringBytes)
        #expect(cfg.maxImagePixelCount == ParserConfig.defaultMaxImagePixelCount)
        #expect(cfg.maxLocaleCount == ParserConfig.defaultMaxLocaleCount)
        #expect(cfg.maxInflatedBytes == ParserConfig.defaultMaxInflatedBytes)
    }

    /// The figures passes-android ships, plus the JSON key ceiling.
    @Test func textCapDefaultsAndTheirLimits() {
        let expected: [ResourceLimit: Int64] = [
            .nameLength: 256, .valueLength: 8192, .stringsEntryCount: 1024, .stringsSize: 1_048_576,
            .certificateCount: 8, .jsonKeyCount: 4096, .fieldCount: 256,
            .passTextLength: 65_536,
        ]
        for (limit, value) in expected {
            #expect(limit.limitFrom(ParserConfig()) == value)
        }
    }

    /// Android `ParserConfig.DEFAULT_MAX_INFLATED_BYTES`; the two kernels share one budget.
    @Test func inflatedBudgetDefaultMatchesAndroid() {
        #expect(ParserConfig.defaultMaxInflatedBytes == 32 * 1024 * 1024)
        #expect(ResourceLimit.inflatedSize.limitFrom(ParserConfig()) == 32 * 1024 * 1024)
    }
}
