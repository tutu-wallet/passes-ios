import PassesCore
import Testing

@testable import PassesUI

/// `signatureStatusWords`: the kernel's words for a pass's signature status, for a host that
/// shows no badge to draw.
@Suite("Signature status words")
struct SignatureStatusWordsTests {

    /// Built from the kind enum through an exhaustive switch, so a fifth status cannot go untested.
    private static let everyStatus: [SignatureStatus] = SignatureStatusKind.allCases.map {
        switch $0 {
        case .unsigned: return .unsigned
        case .selfSigned: return .selfSigned
        case .appleVerified: return .appleVerified
        case .certChainIncomplete: return .certChainIncomplete
        }
    }

    private static let otherWords = SignatureWords(
        appleVerified: "one", selfSigned: "two", certChainIncomplete: "three", unsigned: "four")

    @Test func eachStatusYieldsItsWords() {
        let english = PassLocale("en")
        #expect(signatureStatusWords(.appleVerified, locale: english) == "Verified, Apple-issued certificate")
        #expect(signatureStatusWords(.selfSigned, locale: english) == "Unverified, self-signed")
        #expect(
            signatureStatusWords(.certChainIncomplete, locale: english)
                == "Unverified, certificate not confirmed")
        #expect(signatureStatusWords(.unsigned, locale: english) == "Unverified, no signature")
        #expect(Self.everyStatus.count == 4)
    }

    @Test func onlyAnAppleVerifiedPassReadsAsVerified() {
        for status in Self.everyStatus {
            let words = signatureStatusWords(status, locale: PassLocale("en"))
            let lead = status == .appleVerified ? "Verified, " : "Unverified, "
            #expect(words.hasPrefix(lead), "\(status)")
        }
    }

    @Test func theFourAreDistinctAndNotBlankInEveryLanguageTheKernelHas() {
        #expect(!signatureWordsByLanguage.isEmpty)
        for (language, table) in signatureWordsByLanguage {
            let words = Self.everyStatus.map(table.of)
            #expect(words.allSatisfy { !$0.trimmingCharacters(in: .whitespaces).isEmpty }, "blank in \(language)")
            #expect(Set(words).count == words.count, "two statuses share words in \(language)")
        }
    }

    @Test func englishIsTheOnlyLanguageTheKernelHasToday() {
        // A second language changes every document that says English is the only one.
        #expect(Set(signatureWordsByLanguage.keys) == ["en"])
        #expect(signatureWordsByLanguage["en"] == englishSignatureWords)
    }

    @Test func aLocaleTheKernelHasNoWordsForGetsEnglish() {
        for tag in ["tlh", "zz-ZZ", ""] {
            for status in Self.everyStatus {
                #expect(
                    signatureStatusWords(status, locale: PassLocale(tag))
                        == signatureStatusWords(status, locale: PassLocale("en")),
                    "tag '\(tag)', \(status)")
            }
        }
    }

    @Test func aTagIsMatchedByItsLanguageWhateverItsRegionOrScript() {
        let table = ["xx": Self.otherWords, "en": englishSignatureWords]
        for tag in ["xx", "xx-YY", "xx_YY", "xx-Latn-YY"] {
            #expect(signatureWords(for: PassLocale(tag), in: table) == Self.otherWords, "\(tag)")
        }
        for tag in ["en", "en-GB", "en_US"] {
            #expect(signatureWords(for: PassLocale(tag), in: table) == englishSignatureWords, "\(tag)")
        }
    }

    @Test func theLanguageEndsAtTheFirstSeparator() {
        let table = ["xx": Self.otherWords, "en": englishSignatureWords]
        #expect(signatureWords(for: PassLocale("xx-\u{0301}YY"), in: table) == Self.otherWords)
    }

    @Test func aLanguageMissingFromTheTableGetsEnglishAndNeverAnotherLanguage() {
        let table = ["xx": Self.otherWords, "en": englishSignatureWords]
        // Compared exactly, as passes-core compares a pass's own locales: no case folding, no trim.
        let malformed = ["-", "_", "-xx", "_xx", " xx", "xx ", "XX", "Xx-YY", "\u{202E}xx", "xx\u{0}"]
        for tag in ["xy", "x", "xxx", "yy-xx", ""] + malformed {
            #expect(signatureWords(for: PassLocale(tag), in: table) == englishSignatureWords, "tag '\(tag)'")
        }
    }

    @Test func theWordsComeFromOneFunctionOfAStatusAndALocale() {
        // The exact-arity reference fails to compile if a parameter is added or retyped, even a
        // defaulted one; the locale has no default.
        let locked: (SignatureStatus, PassLocale) -> String = signatureStatusWords(_:locale:)
        #expect(locked(.unsigned, PassLocale("en")) == "Unverified, no signature")
    }
}
