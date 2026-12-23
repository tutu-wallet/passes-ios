import Foundation
import Testing

@testable import PassesCore

private func zip(_ name: String) -> Data {
    Data(ZipFixture.zip([ZipFixture.Entry(name, [0x78])]))
}

@Suite("PassBundleReader surface")
struct PassBundleSurfaceTests {
    @Test func sniffRecognisesABundleFromTheFirstLocalHeader() {
        #expect(sniffPassBundle(zip("first.pkpass").prefix(PassBundleSniff.recommendedHeaderBytes)) == .bundle)
        #expect(sniffPassBundle(zip("MIXED.PkPass")) == .bundle)
        #expect(sniffPassBundle((Data([0, 0]) + zip("a.pkpass")).dropFirst(2)) == .bundle)
    }

    @Test func recommendedHeaderHoldsA255ByteName() {
        let name = String(repeating: "a", count: 248) + ".pkpass"
        #expect(PassBundleSniff.recommendedHeaderBytes == 285)
        #expect(sniffPassBundle(zip(name).prefix(PassBundleSniff.recommendedHeaderBytes)) == .bundle)
        #expect(sniffPassBundle(zip(name).prefix(PassBundleSniff.recommendedHeaderBytes - 1)) == .undetermined)
    }

    @Test func sniffAppliesTheDefaultAllowlist() {
        for name in ["pass.json", "passes/1.pkpass", "__MACOSX/._a.pkpass", ".DS_Store"] {
            #expect(sniffPassBundle(zip(name)) == .notBundle, "\(name)")
        }
    }

    @Test func sniffIsUndeterminedWhenTheHeaderCannotDecide() {
        let undecidable = [
            zip("first.pkpass").prefix(12),
            Data("not a zip at all, but long enough to hold a header".utf8),
            Data(), Data(ZipFixture.zip([])), zip("passes/"), zip(""),
        ]
        for header in undecidable {
            #expect(sniffPassBundle(header) == .undetermined)
        }
    }

    @Test func formatConstantsAreApples() {
        #expect(PassBundleReaderFactory.mimeType == "application/vnd.apple.pkpasses")
        #expect(PassBundleReaderFactory.fileExtension == "pkpasses")
        #expect(PassBundleReaderFactory.passEntryExtension == "pkpass")
    }

    @Test func configDefaultsAreConservative() {
        let config = BundleConfig()
        #expect(config.maxEntries == 200)
        #expect(config.maxEntryBytes == ParserConfig.defaultMaxArchiveBytes)
        #expect(config.maxCumulativeBytes == 256 * 1024 * 1024)
        #expect(config.maxArchiveBytes == 256 * 1024 * 1024)
        #expect(config.allowlist.accepts("a.pkpass") && !config.allowlist.accepts("a.pdf"))
    }

    @Test func limitFromReadsTheMatchingField() {
        let config = BundleConfig(maxArchiveBytes: 1, maxEntries: 2, maxEntryBytes: 3, maxCumulativeBytes: 4)
        #expect(BundleLimit.allCases.map { $0.limitFrom(config) } == [1, 2, 3, 4])
    }

    @Test func everyRejectionHasItsOwnFailureReason() {
        let all: [BundleRejection] =
            [.notAZipArchive, .sourceUnreadable, .unsafeEntryName, .duplicateEntryName]
            + BundleLimit.allCases.map { .limitExceeded(limit: $0) }
        #expect(all.map { $0.toFailureReason() } == BundleFailureReason.allCases)
    }
}
