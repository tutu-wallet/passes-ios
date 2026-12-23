import Crypto
import Foundation
import SwiftASN1
import Testing
@_spi(CMS) import X509

@testable import PassesCore

/// Which certificates may sit between a signer and a bundled root: issuer constraints and validity.
@Suite("SignatureChainConstraints")
struct SignatureChainConstraintTests {

    private let manifest = [UInt8]("{\"pass.json\":\"abc\"}".utf8)

    // MARK: - Issuer constraints

    /// Ways an issuer between the signer and a trusted root can be, or fail to be, allowed to issue.
    enum IssuerShape: CaseIterable {
        case caWithPathLengthZero
        case notACA
        case noBasicConstraints
        case caBelowPathLengthZeroCA
        case keyUsageWithoutCertSign
        case versionOneNoExtensions
        case unknownCriticalExtension
        case undecodableKeyUsage
        case nameConstraintViolated
        case nameConstraintMet

        var shouldVerify: Bool { self == .caWithPathLengthZero || self == .nameConstraintMet }

        private func makeSigner(issuer: SignatureTestSupport.Issued) throws -> SignatureTestSupport.Issued {
            let name: String
            switch self {
            case .nameConstraintViolated: name = "other.example"
            case .nameConstraintMet: name = "permitted.example"
            default: return try SignatureTestSupport.makeLeaf(commonName: "Leaf", issuer: issuer)
            }
            return try SignatureTestSupport.makeCertificate(
                commonName: "Leaf", issuer: issuer,
                extensions: try Certificate.Extensions {
                    Critical(BasicConstraints.notCertificateAuthority)
                    SubjectAlternativeNames([.dnsName(name)])
                })
        }

        /// Builds the chain under `root` and returns the signer plus the issuers above it.
        func build(root: SignatureTestSupport.Issued) throws -> (SignatureTestSupport.Issued, [Certificate]) {
            func issuer(
                _ name: String,
                under parent: SignatureTestSupport.Issued,
                version: Certificate.Version = .v3,
                extensions: Certificate.Extensions
            ) throws -> SignatureTestSupport.Issued {
                try SignatureTestSupport.makeCertificate(
                    commonName: name, issuer: parent, version: version, extensions: extensions)
            }
            let leafIssuer: SignatureTestSupport.Issued
            var above: [Certificate] = []
            switch self {
            case .caWithPathLengthZero:
                leafIssuer = try issuer(
                    "CA", under: root,
                    extensions: try Certificate.Extensions {
                        Critical(BasicConstraints.isCertificateAuthority(maxPathLength: 0))
                    })
            case .notACA:
                leafIssuer = try issuer(
                    "NotCA", under: root,
                    extensions: try Certificate.Extensions {
                        Critical(BasicConstraints.notCertificateAuthority)
                    })
            case .noBasicConstraints:
                leafIssuer = try issuer(
                    "NoBC", under: root,
                    extensions: try Certificate.Extensions {
                        Critical(KeyUsage(digitalSignature: true, keyCertSign: true))
                    })
            case .caBelowPathLengthZeroCA:
                let upper = try issuer(
                    "Upper", under: root,
                    extensions: try Certificate.Extensions {
                        Critical(BasicConstraints.isCertificateAuthority(maxPathLength: 0))
                    })
                above = [upper.certificate]
                leafIssuer = try issuer(
                    "Lower", under: upper,
                    extensions: try Certificate.Extensions {
                        Critical(BasicConstraints.isCertificateAuthority(maxPathLength: nil))
                    })
            case .keyUsageWithoutCertSign:
                leafIssuer = try issuer(
                    "NoCertSign", under: root,
                    extensions: try Certificate.Extensions {
                        Critical(BasicConstraints.isCertificateAuthority(maxPathLength: nil))
                        Critical(KeyUsage(digitalSignature: true))
                    })
            case .versionOneNoExtensions:
                leafIssuer = try issuer("V1", under: root, version: .v1, extensions: Certificate.Extensions())
            case .unknownCriticalExtension:
                leafIssuer = try issuer(
                    "Unknown", under: root,
                    extensions: try Certificate.Extensions {
                        Critical(BasicConstraints.isCertificateAuthority(maxPathLength: nil))
                        Certificate.Extension(
                            oid: ASN1ObjectIdentifier(arrayLiteral: 1, 3, 6, 1, 4, 1, 99999, 1),
                            critical: true, value: [0x05, 0x00])
                    })
            case .undecodableKeyUsage:
                leafIssuer = try issuer(
                    "BadKeyUsage", under: root,
                    extensions: try Certificate.Extensions {
                        Critical(BasicConstraints.isCertificateAuthority(maxPathLength: nil))
                        Certificate.Extension(
                            oid: .X509ExtensionID.keyUsage, critical: true, value: [0x05, 0x00])
                    })
            case .nameConstraintViolated, .nameConstraintMet:
                leafIssuer = try issuer(
                    "Constrained", under: root,
                    extensions: try Certificate.Extensions {
                        Critical(BasicConstraints.isCertificateAuthority(maxPathLength: nil))
                        Critical(NameConstraints(permittedDNSDomains: ["permitted.example"]))
                    })
            }
            let signer = try makeSigner(issuer: leafIssuer)
            return (signer, above + [leafIssuer.certificate])
        }
    }

    private func verifyRow(
        _ shape: IssuerShape, config: ParserConfig, embedIntermediates: Bool, wireOrder: Bool = false
    ) throws -> SignatureVerifyResult {
        let root = try SignatureTestSupport.makeRoot(commonName: "Root")
        let (signer, issuers) = try shape.build(root: root)
        let signature =
            wireOrder
            ? try SignatureTestSupport.signWithWireOrderSignedAttrs(manifestBytes: manifest, signer: signer)
            : try SignatureTestSupport.sign(
                manifestBytes: manifest, signer: signer, intermediates: embedIntermediates ? issuers : [])
        return SignatureTestSupport.verify(
            signatureBytes: signature, manifestBytes: manifest, config: config,
            trustAnchors: [root.certificate], knownIntermediates: embedIntermediates ? [] : issuers)
    }

    @Test(arguments: IssuerShape.allCases, [true, false])
    func issuerShapeLenient(shape: IssuerShape, embedded: Bool) throws {
        let result = try verifyRow(shape, config: ParserConfig(), embedIntermediates: embedded)
        #expect(result == (shape.shouldVerify ? .ok(.appleVerified) : .ok(.certChainIncomplete)))
    }

    @Test(arguments: IssuerShape.allCases, [true, false])
    func issuerShapeStrict(shape: IssuerShape, embedded: Bool) throws {
        let result = try verifyRow(shape, config: .strict, embedIntermediates: embedded)
        #expect(result == (shape.shouldVerify ? .ok(.appleVerified) : .failed(.signatureUntrusted)))
    }

    @Test(arguments: IssuerShape.allCases)
    func issuerShapeThroughWireOrderFallback(shape: IssuerShape) throws {
        let lenient = try verifyRow(shape, config: ParserConfig(), embedIntermediates: false, wireOrder: true)
        #expect(lenient == (shape.shouldVerify ? .ok(.appleVerified) : .ok(.certChainIncomplete)))
        let strict = try verifyRow(shape, config: .strict, embedIntermediates: false, wireOrder: true)
        #expect(strict == (shape.shouldVerify ? .ok(.appleVerified) : .failed(.signatureUntrusted)))
    }

    /// A bad candidate with the same name and key as a good issuer must not hide the good path,
    /// whichever order the candidates are offered in.
    @Test(arguments: [true, false])
    func badCandidateIssuerDoesNotHideGoodOne(badFirst: Bool) throws {
        let root = try SignatureTestSupport.makeRoot(commonName: "Root")
        let key = Certificate.PrivateKey(P256.Signing.PrivateKey())
        let good = try SignatureTestSupport.makeCertificate(
            commonName: "Twin", issuer: root,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.isCertificateAuthority(maxPathLength: 0))
            }, key: key)
        let bad = try SignatureTestSupport.makeCertificate(
            commonName: "Twin", issuer: root,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
            }, key: key)
        let signer = try SignatureTestSupport.makeLeaf(commonName: "Leaf", issuer: good)
        let signature = try SignatureTestSupport.sign(manifestBytes: manifest, signer: signer)
        let candidates = badFirst ? [bad.certificate, good.certificate] : [good.certificate, bad.certificate]
        let result = SignatureTestSupport.verify(
            signatureBytes: signature, manifestBytes: manifest, config: .strict,
            trustAnchors: [root.certificate], knownIntermediates: candidates)
        #expect(result == .ok(.appleVerified))
    }

    // MARK: - Validity dates

    /// Where in a chain a certificate falls outside its validity period.
    enum DateShape: CaseIterable {
        case expiredSigner
        case notYetValidSigner
        case expiredIntermediate
        case notYetValidIntermediate

        func build(root: SignatureTestSupport.Issued) throws -> (SignatureTestSupport.Issued, [Certificate]) {
            let leafExtensions = try Certificate.Extensions { Critical(BasicConstraints.notCertificateAuthority) }
            let caExtensions = try Certificate.Extensions {
                Critical(BasicConstraints.isCertificateAuthority(maxPathLength: nil))
            }
            let day: TimeInterval = 86400
            switch self {
            case .expiredSigner:
                let signer = try SignatureTestSupport.makeCertificate(
                    commonName: "Leaf", issuer: root, extensions: leafExtensions,
                    notValidAfter: Date().addingTimeInterval(-day))
                return (signer, [])
            case .notYetValidSigner:
                let signer = try SignatureTestSupport.makeCertificate(
                    commonName: "Leaf", issuer: root, extensions: leafExtensions,
                    notValidBefore: Date().addingTimeInterval(day))
                return (signer, [])
            case .notYetValidIntermediate:
                let ca = try SignatureTestSupport.makeCertificate(
                    commonName: "CA", issuer: root, extensions: caExtensions,
                    notValidBefore: Date().addingTimeInterval(day))
                let signer = try SignatureTestSupport.makeLeaf(commonName: "Leaf", issuer: ca)
                return (signer, [ca.certificate])
            case .expiredIntermediate:
                let ca = try SignatureTestSupport.makeCertificate(
                    commonName: "CA", issuer: root, extensions: caExtensions,
                    notValidAfter: Date().addingTimeInterval(-day))
                let signer = try SignatureTestSupport.makeCertificate(
                    commonName: "Leaf", issuer: ca, extensions: leafExtensions,
                    notValidBefore: Date().addingTimeInterval(-2 * day + 3600))
                return (signer, [ca.certificate])
            }
        }
    }

    private func verifyDateRow(
        _ shape: DateShape, config: ParserConfig, wireOrder: Bool
    ) throws -> SignatureVerifyResult {
        let root = try SignatureTestSupport.makeRoot(commonName: "Root")
        let (signer, issuers) = try shape.build(root: root)
        let signature =
            wireOrder
            ? try SignatureTestSupport.signWithWireOrderSignedAttrs(manifestBytes: manifest, signer: signer)
            : try SignatureTestSupport.sign(manifestBytes: manifest, signer: signer, intermediates: issuers)
        return SignatureTestSupport.verify(
            signatureBytes: signature, manifestBytes: manifest, config: config,
            trustAnchors: [root.certificate], knownIntermediates: wireOrder ? issuers : [])
    }

    @Test(arguments: DateShape.allCases, [false, true])
    func certificateOutsideValidityIsNotAppleVerified(shape: DateShape, wireOrder: Bool) throws {
        let lenient = try verifyDateRow(shape, config: ParserConfig(), wireOrder: wireOrder)
        #expect(lenient == .ok(.certChainIncomplete))
        let strict = try verifyDateRow(shape, config: .strict, wireOrder: wireOrder)
        #expect(strict == .failed(.signatureUntrusted))
    }

    /// The same chain verifies when the injected time falls inside every validity period.
    @Test(arguments: DateShape.allCases)
    func outsideValidityChainVerifiesAtAnEarlierOrLaterTime(shape: DateShape) throws {
        let root = try SignatureTestSupport.makeRoot(commonName: "Root")
        let (signer, issuers) = try shape.build(root: root)
        let signature = try SignatureTestSupport.sign(manifestBytes: manifest, signer: signer, intermediates: issuers)
        let times: [DateShape: Date] = [
            .expiredSigner: Date().addingTimeInterval(-3600 * 24 * 1.5),
            .notYetValidSigner: Date().addingTimeInterval(3600 * 24 * 1.5),
            .expiredIntermediate: Date().addingTimeInterval(-3600 * 24 * 1.5),
            .notYetValidIntermediate: Date().addingTimeInterval(3600 * 24 * 1.5),
        ]
        let result = SignatureTestSupport.verify(
            signatureBytes: signature, manifestBytes: manifest, config: .strict,
            trustAnchors: [root.certificate], knownIntermediates: [], now: try #require(times[shape]))
        #expect(result == .ok(.appleVerified))
    }

    /// An expired issuer beside a valid one with the same name and key must not hide the valid path.
    @Test(arguments: [true, false])
    func expiredCandidateIssuerDoesNotHideValidOne(expiredFirst: Bool) throws {
        let root = try SignatureTestSupport.makeRoot(commonName: "Root")
        let key = Certificate.PrivateKey(P256.Signing.PrivateKey())
        let extensions = try Certificate.Extensions {
            Critical(BasicConstraints.isCertificateAuthority(maxPathLength: nil))
        }
        let valid = try SignatureTestSupport.makeCertificate(
            commonName: "Twin", issuer: root, extensions: extensions, key: key)
        let expired = try SignatureTestSupport.makeCertificate(
            commonName: "Twin", issuer: root, extensions: extensions, key: key,
            notValidAfter: Date().addingTimeInterval(-3600))
        let signer = try SignatureTestSupport.makeLeaf(commonName: "Leaf", issuer: valid)
        let signature = try SignatureTestSupport.sign(manifestBytes: manifest, signer: signer)
        let candidates =
            expiredFirst ? [expired.certificate, valid.certificate] : [valid.certificate, expired.certificate]
        let result = SignatureTestSupport.verify(
            signatureBytes: signature, manifestBytes: manifest, config: .strict,
            trustAnchors: [root.certificate], knownIntermediates: candidates)
        #expect(result == .ok(.appleVerified))
    }

    /// The trust anchor's own dates are not checked, as with Android's PKIX builder.
    @Test func expiredTrustAnchorStillAnchors() throws {
        let root = try SignatureTestSupport.makeRoot(
            commonName: "Root", notValidAfter: Date().addingTimeInterval(-3600))
        let signer = try SignatureTestSupport.makeLeaf(commonName: "Leaf", issuer: root)
        let signature = try SignatureTestSupport.sign(manifestBytes: manifest, signer: signer)
        let result = SignatureTestSupport.verify(
            signatureBytes: signature, manifestBytes: manifest, config: .strict,
            trustAnchors: [root.certificate], knownIntermediates: [])
        #expect(result == .ok(.appleVerified))
    }

    /// A changed manifest is a mismatch whatever the signer's dates.
    @Test func expiredSignerWithTamperedManifestIsStillAMismatch() throws {
        let root = try SignatureTestSupport.makeRoot(commonName: "Root")
        let (signer, _) = try DateShape.expiredSigner.build(root: root)
        let signature = try SignatureTestSupport.sign(manifestBytes: manifest, signer: signer)
        let result = SignatureTestSupport.verify(
            signatureBytes: signature, manifestBytes: [0x7B, 0x7D], config: ParserConfig(),
            trustAnchors: [root.certificate], knownIntermediates: [])
        #expect(result == .failed(.manifestSignatureMismatch))
    }

    /// Self-issued classification ignores dates, as Android's `isSelfSigned` does.
    @Test func expiredSelfSignedSignerIsStillSelfSigned() throws {
        let signer = try SignatureTestSupport.makeRoot(
            commonName: "Self", notValidAfter: Date().addingTimeInterval(-3600))
        let signature = try SignatureTestSupport.sign(manifestBytes: manifest, signer: signer)
        let unrelated = try SignatureTestSupport.makeRoot(commonName: "Unrelated")
        let result = SignatureTestSupport.verify(
            signatureBytes: signature, manifestBytes: manifest, config: ParserConfig(),
            trustAnchors: [unrelated.certificate], knownIntermediates: [])
        #expect(result == .ok(.selfSigned))
    }

    /// How a signature blob writes its lengths; the verifier must treat all three alike.
    enum Encoding: CaseIterable {
        case definite
        case indefiniteOutside
        case indefiniteThroughout

        func apply(_ signature: [UInt8]) throws -> [UInt8] {
            let root = try DER.parse(signature)
            switch self {
            case .definite: return signature
            case .indefiniteOutside: return indefinite(root) { Array($0.encodedBytes) }
            case .indefiniteThroughout: return indefiniteThroughout(root)
            }
        }

        private func indefiniteThroughout(_ node: ASN1Node) -> [UInt8] {
            indefinite(node, child: indefiniteThroughout)
        }

        private func indefinite(_ node: ASN1Node, child: (ASN1Node) -> [UInt8]) -> [UInt8] {
            guard let children = constructedChildren(of: node) else { return Array(node.encodedBytes) }
            return [node.encodedBytes.first!, 0x80] + children.flatMap(child) + [0x00, 0x00]
        }
    }

    /// The signer plus `intermediates` more certificates are embedded; `verify` runs strict.
    private func verifyDeepChain(
        intermediates count: Int, encoding: Encoding
    ) throws -> SignatureVerifyResult {
        let root = try SignatureTestSupport.makeRoot(commonName: "Root")
        var issuer = root
        var embedded: [Certificate] = []
        for index in 0..<count {
            issuer = try SignatureTestSupport.makeIntermediate(commonName: "CA\(index)", issuer: issuer)
            embedded.append(issuer.certificate)
        }
        let signer = try SignatureTestSupport.makeLeaf(commonName: "Leaf", issuer: issuer)
        let signature = try SignatureTestSupport.sign(
            manifestBytes: manifest, signer: signer, intermediates: embedded)
        return SignatureTestSupport.verify(
            signatureBytes: try encoding.apply(signature), manifestBytes: manifest, config: .strict,
            trustAnchors: [root.certificate], knownIntermediates: [])
    }

    @Test(arguments: Encoding.allCases)
    func eightEmbeddedCertificatesAreAccepted(encoding: Encoding) throws {
        #expect(try verifyDeepChain(intermediates: 7, encoding: encoding) == .ok(.appleVerified))
    }

    @Test(arguments: Encoding.allCases)
    func nineEmbeddedCertificatesAreRefused(encoding: Encoding) throws {
        #expect(
            try verifyDeepChain(intermediates: 8, encoding: encoding) == .failed(.signatureCryptoFailure))
    }

    /// Layers of two same-key issuers each: refused for their number alone.
    @Test func layeredTwinIssuersAreRefused() throws {
        let root = try SignatureTestSupport.makeRoot(commonName: "Root")
        let extensions = try Certificate.Extensions {
            Critical(BasicConstraints.isCertificateAuthority(maxPathLength: nil))
        }
        var parent = root
        var embedded: [Certificate] = []
        for layer in 0..<14 {
            let key = Certificate.PrivateKey(P256.Signing.PrivateKey())
            let first = try SignatureTestSupport.makeCertificate(
                commonName: "Layer\(layer)", issuer: parent, extensions: extensions, key: key)
            let second = try SignatureTestSupport.makeCertificate(
                commonName: "Layer\(layer)", issuer: parent, extensions: extensions, key: key)
            embedded += [first.certificate, second.certificate]
            parent = first
        }
        let signer = try SignatureTestSupport.makeLeaf(commonName: "Leaf", issuer: parent)
        let signature = try SignatureTestSupport.sign(
            manifestBytes: manifest, signer: signer, intermediates: embedded)
        let result = SignatureTestSupport.verify(
            signatureBytes: signature, manifestBytes: manifest, config: ParserConfig(),
            trustAnchors: [root.certificate], knownIntermediates: [])
        #expect(result == .failed(.signatureCryptoFailure))
    }

    /// Two embedded certificates sharing subject and key but not alternative names are refused;
    /// the same pair without differing names is fine.
    @Test(arguments: [true, false], Encoding.allCases)
    func embeddedSameKeyIssuersNeedMatchingNames(differingNames: Bool, encoding: Encoding) throws {
        let root = try SignatureTestSupport.makeRoot(commonName: "Root")
        let key = Certificate.PrivateKey(P256.Signing.PrivateKey())
        let plain = try Certificate.Extensions {
            Critical(BasicConstraints.isCertificateAuthority(maxPathLength: nil))
        }
        let named = try Certificate.Extensions {
            Critical(BasicConstraints.isCertificateAuthority(maxPathLength: nil))
            SubjectAlternativeNames([.dnsName("twin.example")])
        }
        let good = try SignatureTestSupport.makeCertificate(
            commonName: "Twin", issuer: root, extensions: plain, key: key)
        let twin = try SignatureTestSupport.makeCertificate(
            commonName: "Twin", issuer: root, extensions: differingNames ? named : plain, key: key)
        let signer = try SignatureTestSupport.makeLeaf(commonName: "Leaf", issuer: good)
        let signature = try SignatureTestSupport.sign(
            manifestBytes: manifest, signer: signer, intermediates: [twin.certificate, good.certificate])
        let result = SignatureTestSupport.verify(
            signatureBytes: try encoding.apply(signature), manifestBytes: manifest, config: .strict,
            trustAnchors: [root.certificate], knownIntermediates: [])
        #expect(result == (differingNames ? .failed(.signatureCryptoFailure) : .ok(.appleVerified)))
    }

    /// The signer's extended key usage is not checked, even when critical.
    @Test func criticalExtendedKeyUsageOnSignerIsAccepted() throws {
        let root = try SignatureTestSupport.makeRoot(commonName: "Root")
        let signer = try SignatureTestSupport.makeCertificate(
            commonName: "Leaf", issuer: root,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                Critical(try ExtendedKeyUsage([.codeSigning]))
            })
        let signature = try SignatureTestSupport.sign(manifestBytes: manifest, signer: signer)
        let result = SignatureTestSupport.verify(
            signatureBytes: signature, manifestBytes: manifest, config: .strict,
            trustAnchors: [root.certificate], knownIntermediates: [])
        #expect(result == .ok(.appleVerified))
    }

    @Test func parserVerificationTimeIsNow() {
        #expect(abs(currentVerificationTime().timeIntervalSinceNow) < 5)
    }
}
