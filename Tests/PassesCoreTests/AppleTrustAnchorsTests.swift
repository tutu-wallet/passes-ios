import Crypto
import Foundation
import SwiftASN1
import Testing
import X509

@testable import PassesCore

@Suite("AppleTrustAnchors")
struct AppleTrustAnchorsTests {

    @Test func loadsThreeBundledRoots() throws {
        let anchors = try AppleTrustAnchors.trustAnchors()
        #expect(anchors.count == 3)
    }

    @Test func loadsThreeBundledIntermediates() throws {
        let intermediates = try AppleTrustAnchors.knownIntermediates()
        #expect(intermediates.count == 3)
    }

    @Test func filenameListsMatchLoadedCounts() {
        #expect(AppleTrustAnchors.bundledTrustAnchorFilenames.count == 3)
        #expect(AppleTrustAnchors.bundledIntermediateFilenames.count == 3)
    }

    @Test func anchorsAreDistinct() throws {
        let anchors = try AppleTrustAnchors.trustAnchors()
        let subjects = Set(anchors.map { $0.subject.description })
        #expect(subjects.count == anchors.count)
    }

    @Test func bundledCertificatesMatchPinnedFingerprints() throws {
        let pinnedAnchors: [String: String] = [
            "apple-root-ca": "b0b1730ecbc7ff4505142c49f1295e6eda6bcaed7e2c68c5be91b5a11001f024",
            "apple-root-ca-g2": "c2b9b042dd57830e7d117dac55ac8ae19407d38e41d88f3215bc3a890444a050",
            "apple-root-ca-g3": "63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179",
        ]
        let pinnedIntermediates: [String: String] = [
            "apple-wwdr-g3": "dcf21878c77f4198e4b4614f03d696d89c66c66008d4244e1b99161aac91601f",
            "apple-wwdr-g4": "ea4757885538dd8cb59ff4556f676087d83c85e70902c122e42c0808b5bce14c",
            "apple-wwdr-g6": "bdd4ed6e74691f0c2bfd01be0296197af1379e0418e2d300efa9c3bef642ca30",
        ]
        try expectPinned(
            names: AppleTrustAnchors.bundledTrustAnchorFilenames,
            certs: AppleTrustAnchors.trustAnchors(),
            pinned: pinnedAnchors
        )
        try expectPinned(
            names: AppleTrustAnchors.bundledIntermediateFilenames,
            certs: AppleTrustAnchors.knownIntermediates(),
            pinned: pinnedIntermediates
        )
    }

    @Test func everyBundledCerFileIsListed() throws {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/PassesCore/Resources/certs")
        let onDisk = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasSuffix(".cer") }
            .map { String($0.dropLast(4)) }
        let listed =
            AppleTrustAnchors.bundledTrustAnchorFilenames + AppleTrustAnchors.bundledIntermediateFilenames
        #expect(!onDisk.isEmpty)
        #expect(Set(onDisk) == Set(listed))
    }

    private func expectPinned(names: [String], certs: [Certificate], pinned: [String: String]) throws {
        #expect(Set(names) == Set(pinned.keys))
        #expect(names.count == certs.count)
        for (name, cert) in zip(names, certs) {
            var serializer = DER.Serializer()
            try cert.serialize(into: &serializer)
            let digest = SHA256.hash(data: serializer.serializedBytes)
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            #expect(hex == pinned[name], "\(name)")
        }
    }

    @Test func wwdrG4IsAnIntermediateNotAnAnchor() throws {
        let g4 = try wwdrG4()
        let anchors = try AppleTrustAnchors.trustAnchors()
        #expect(!anchors.contains(g4))
        #expect(g4.subject != g4.issuer)
    }

    @Test func wwdrG4IntermediateAloneIsNotAppleVerified() throws {
        // G4 with only the G2 and G3 roots, which do not issue it, stays certChainIncomplete.
        let fixture = try AppleSignedFixture.load(signatureResource: "signature-without-intermediate")
        let result = SignatureTestSupport.verify(
            signatureBytes: fixture.signature,
            manifestBytes: fixture.manifest,
            config: ParserConfig(),
            trustAnchors: try AppleTrustAnchors.trustAnchors().filter {
                $0.subject.description.contains("G2") || $0.subject.description.contains("G3")
            },
            knownIntermediates: [try wwdrG4()],
            now: AppleSignedFixture.pinnedTime
        )
        #expect(result == .ok(.certChainIncomplete))
    }

    private func wwdrG4() throws -> Certificate {
        let found = try AppleTrustAnchors.knownIntermediates().filter {
            $0.subject.description.contains("OU=G4")
        }
        return try #require(found.first)
    }
}
