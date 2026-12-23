import Testing
@_spi(CMS) import X509

@testable import PassesCore

/// Correct signatures in encodings the library refuses, or that hide the shape a rewrite looks for.
@Suite("SignatureEncoding")
struct SignatureEncodingTests {
    typealias Support = SignatureTestSupport
    typealias Encoding = Support.LengthEncoding

    private static let manifest = [UInt8]("{\"pass.json\":\"abc\"}".utf8)
    private let tamperedManifest = [UInt8]("{\"pass.json\":\"DIFFERENT\"}".utf8)

    enum Shape: CaseIterable {
        case plain, bareRSA, wireOrderAttributes, certificatesReversed, attributesAndCertificatesReversed

        func sign(_ manifest: [UInt8]) throws -> (signature: [UInt8], root: Support.Issued) {
            if self == .bareRSA {
                let root = try Support.makeRSARoot(commonName: "RSA Root")
                let leaf = try Support.makeRSALeaf(commonName: "RSA Leaf", issuer: root)
                let signature = try Support.signBareRSA(
                    manifestBytes: manifest, signer: leaf, digest: .sha256, digestParameters: .absent)
                return (signature, root)
            }
            let root = try Support.makeRoot(commonName: "Root")
            let issuer = try Support.makeIntermediate(commonName: "CA", issuer: root)
            let leaf = try Support.makeLeaf(commonName: "Leaf", issuer: issuer)
            let embedded = [issuer.certificate, root.certificate]
            var signature: [UInt8]
            switch self {
            case .wireOrderAttributes, .attributesAndCertificatesReversed:
                signature = try Support.signWithWireOrderSignedAttrs(
                    manifestBytes: manifest, signer: leaf, extraCertificates: embedded)
            default:
                signature = try Support.sign(manifestBytes: manifest, signer: leaf, intermediates: embedded)
            }
            if self == .certificatesReversed || self == .attributesAndCertificatesReversed {
                signature = try Support.reversingCertificates(signature)
            }
            return (signature, root)
        }
    }

    /// Signed once: RSA keys are slow to make.
    private static let signed = Result {
        try Dictionary(uniqueKeysWithValues: Shape.allCases.map { ($0, try $0.sign(manifest)) })
    }

    private func signed(_ shape: Shape) throws -> (signature: [UInt8], root: Support.Issued) {
        try #require(try Self.signed.get()[shape])
    }

    @Test(arguments: Shape.allCases, Encoding.allCases)
    func aCorrectSignatureIsAppleVerified(shape: Shape, encoding: Encoding) throws {
        let (signature, root) = try signed(shape)
        #expect(verify(try encoding.apply(signature), root: root) == .ok(.appleVerified))
    }

    @Test(arguments: Shape.allCases, Encoding.allCases)
    func aChangedManifestFailsAsTheStrictPathSays(shape: Shape, encoding: Encoding) throws {
        let (signature, root) = try signed(shape)
        let result = verify(try encoding.apply(signature), manifest: tamperedManifest, root: root)
        let attributesUnread = shape == .wireOrderAttributes || shape == .attributesAndCertificatesReversed
        #expect(result == .failed(attributesUnread ? .signatureCryptoFailure : .manifestSignatureMismatch))
    }

    @Test(arguments: Shape.allCases, Encoding.allCases)
    func anUnknownRootIsNotTrusted(shape: Shape, encoding: Encoding) throws {
        let signature = try encoding.apply(try signed(shape).signature)
        let other = try Support.makeRoot(commonName: "Other Root")
        #expect(verify(signature, root: other) == .ok(.certChainIncomplete))
    }

    @Test(arguments: Encoding.allCases, [AppleSignedFixture.Issuer.tixly, .tickster])
    func aRealSignatureIsAppleVerified(encoding: Encoding, issuer: AppleSignedFixture.Issuer) throws {
        let fixture = try AppleSignedFixture.load(issuer)
        let result = verifySignature(
            signatureBytes: try encoding.apply(fixture.signature), manifestBytes: fixture.manifest,
            config: ParserConfig(), now: AppleSignedFixture.pinnedTime)
        #expect(result == .ok(.appleVerified))
    }

    @Test(arguments: Encoding.allCases)
    func everyEncodingComesBackAsTheSameBytes(encoding: Encoding) throws {
        let signature = try signed(.certificatesReversed).signature
        let encoded = try encoding.apply(signature)
        #expect((encoded == signature) == (encoding == .definite))
        #expect(withDefiniteLengths(encoded) == signature)
    }

    @Test func stockLibraryStillRefusesCertificatesOutOfOrder() async throws {
        let (signature, root) = try signed(.certificatesReversed)
        let result = await CMS.isValidSignature(
            dataBytes: Self.manifest, signatureBytes: signature,
            trustRoots: CertificateStore([root.certificate])
        ) { RFC5280Policy() }
        guard case .failure(.invalidCMSBlock) = result else {
            Issue.record("the library now accepts certificates out of order: \(result)")
            return
        }
    }

    private func verify(
        _ signature: [UInt8], manifest: [UInt8]? = nil, root: Support.Issued
    ) -> SignatureVerifyResult {
        Support.verify(
            signatureBytes: signature, manifestBytes: manifest ?? Self.manifest, config: ParserConfig(),
            trustAnchors: [root.certificate], knownIntermediates: [])
    }
}
