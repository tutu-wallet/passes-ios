import Foundation
import SwiftASN1
@_spi(CMS) @_spi(DisableValidityCheck) import X509

/// What a detached CMS signature over the manifest bytes amounts to. A missing `signature` entry is the
/// caller's to report; this never says unsigned.
internal enum SignatureVerifyResult: Equatable {
    case ok(SignatureStatus)
    case failed(TamperReason)
    /// The signature embeds more than `ParserConfig.maxCertificates` certificates.
    case tooManyCertificates
}

/// Verifies a detached PKCS#7 signature against `manifest.json` and classifies its chain by `ChainPolicy`.
/// Never throws. Unsorted `signedAttrs` are covered in `docs/CMS_WIRE_ORDER_SIGNEDATTRS.md`.
internal func verifySignature(
    signatureBytes: [UInt8],
    manifestBytes: [UInt8],
    config: ParserConfig,
    now: Date
) -> SignatureVerifyResult {
    do {
        let anchors = try AppleTrustAnchors.trustAnchors()
        let intermediates = try AppleTrustAnchors.knownIntermediates()
        return runBlocking {
            await classify(
                signatureBytes: signatureBytes,
                manifestBytes: manifestBytes,
                config: config,
                trust: TrustContext(anchors: anchors, intermediates: intermediates, now: now)
            )
        }
    } catch {
        // Anchor loading failed (stripped bundle / corrupt .cer). Collapse onto the documented
        // crypto-failure arm, mirroring Android's outer runCatching.
        return .failed(.signatureCryptoFailure)
    }
}

/// **Test seam, not for production.** Verifies against the caller's anchors, since tests cannot sign
/// under Apple's.
internal func verifySignatureAgainstAnchorsForTesting(
    signatureBytes: [UInt8],
    manifestBytes: [UInt8],
    config: ParserConfig,
    trustAnchors: [Certificate],
    knownIntermediates: [Certificate],
    now: Date = currentVerificationTime()
) -> SignatureVerifyResult {
    runBlocking {
        await classify(
            signatureBytes: signatureBytes,
            manifestBytes: manifestBytes,
            config: config,
            trust: TrustContext(anchors: trustAnchors, intermediates: knownIntermediates, now: now)
        )
    }
}

/// The time the parser checks chains at. A function so a test can hold it to the current time.
internal func currentVerificationTime() -> Date { Date() }

/// What a chain must reach, and when it must be valid.
private struct TrustContext {
    let anchors: [Certificate]
    let intermediates: [Certificate]
    let now: Date
}

private func classify(
    signatureBytes: [UInt8],
    manifestBytes: [UInt8],
    config: ParserConfig,
    trust: TrustContext
) async -> SignatureVerifyResult {
    let signatureBytes = withDefiniteLengths(signatureBytes)
    let certificates = embeddedCertificates(signatureBytes)
    if certificates.count > config.maxCertificates { return .tooManyCertificates }
    if repeatsKeyUnderOtherNames(certificates) { return .failed(.signatureCryptoFailure) }
    let result = await verifyCMS(
        dataBytes: manifestBytes,
        signatureBytes: signatureBytes,
        trust: trust
    )

    switch result {
    case .success:
        return .ok(.appleVerified)
    case .failure(.unableToValidateSigner(let failure)):
        // Signature math is valid but no chain met the policy and reached a bundled Apple root.
        return chainVerdict(signer: failure.signer, config: config)
    case .failure(.invalidCMSBlock(let block)):
        // Offered to the fallback for every structural rejection, not only ordering ones; it
        // self-gates and returns nil for anything it cannot soundly recover.
        let recovered = await wireOrderFallbackVerdict(
            signatureBytes: signatureBytes,
            manifestBytes: manifestBytes,
            config: config,
            trust: trust
        )
        return recovered ?? .failed(classifyInvalidBlock(block.reason))
    }
}

/// Recovers a pass whose `signedAttrs` were signed unsorted. Nil, never a reason of its own, leaves the
/// strict path's verdict standing. See `docs/CMS_WIRE_ORDER_SIGNEDATTRS.md`.
private func wireOrderFallbackVerdict(
    signatureBytes: [UInt8],
    manifestBytes: [UInt8],
    config: ParserConfig,
    trust: TrustContext
) async -> SignatureVerifyResult? {
    guard
        let wire = prepareWireOrderFallback(
            signatureBytes: signatureBytes,
            manifestBytes: manifestBytes
        )
    else {
        return nil
    }
    let result = await verifyCMS(
        dataBytes: wire.attributeBytes,
        signatureBytes: wire.strippedSignatureBytes,
        trust: trust
    )
    switch result {
    case .success:
        return .ok(.appleVerified)
    case .failure(.unableToValidateSigner(let failure)):
        return chainVerdict(signer: failure.signer, config: config)
    case .failure(.invalidCMSBlock):
        return nil
    }
}

/// The single `CMS.isValidSignature` call site, so the strict path and the fallback cannot diverge in
/// anchors, intermediates, policy, or the algorithm pre-pass.
private func verifyCMS(
    dataBytes: [UInt8],
    signatureBytes: [UInt8],
    trust: TrustContext
) async -> CMS.SignatureVerificationResult {
    await CMS.isValidSignature(
        dataBytes: dataBytes,
        signatureBytes: normalizeCMSSignatureAlgorithm(signatureBytes),
        additionalIntermediateCertificates: trust.intermediates,
        trustRoots: CertificateStore(trust.anchors),
        diagnosticCallback: nil
    ) {
        ChainPolicy(now: trust.now)
    }
}

/// Maps a signer whose signature verified but whose chain failed the policy or reached no bundled
/// Apple root onto the config-gated trust arms. Shared by the strict path and the wire-order fallback.
private func chainVerdict(signer: Certificate, config: ParserConfig) -> SignatureVerifyResult {
    if !config.acceptSelfSignedCertificates {
        return .failed(.signatureUntrusted)
    }
    return isSelfIssued(signer) ? .ok(.selfSigned) : .ok(.certChainIncomplete)
}

/// Maps the library's free-text reason onto a `TamperReason` by stable substrings, so a reworded one
/// degrades to `signatureCryptoFailure`.
private func classifyInvalidBlock(_ reason: String) -> TamperReason {
    let lower = reason.lowercased()
    let signerMissing =
        lower.contains("locate signing certificate") || lower.contains("too many signatures")
        || lower.contains("no attached content")
    if signerMissing {
        return .signerCertificateMissing
    }
    let signatureMismatch =
        lower.contains("invalid signature") || lower.contains("message digest mismatch")
        || lower.contains("digest")
    if signatureMismatch {
        return .manifestSignatureMismatch
    }
    return .signatureCryptoFailure
}

/// Judged on the signer alone; Android also requires it to be the only embedded certificate.
private func isSelfIssued(_ cert: Certificate) -> Bool {
    cert.issuer == cert.subject
}

/// The nodes of the signature's certificate set, none of them built into a certificate yet.
private func embeddedCertificates(_ signatureBytes: [UInt8]) -> [ASN1Node] {
    guard let signedData = signedDataFields(signatureBytes) else { return [] }
    let tag = ASN1Identifier(tagWithNumber: 0, tagClass: .contextSpecific)
    guard let field = signedData.first(where: { $0.identifier == tag }) else { return [] }
    return constructedChildren(of: field) ?? []
}

/// True if two certificates share a subject and key but differ in alternative names, which the
/// library's loop check would treat as distinct paths.
private func repeatsKeyUnderOtherNames(_ nodes: [ASN1Node]) -> Bool {
    let certificates = nodes.compactMap { try? Certificate(derEncoded: $0) }
    for (index, first) in certificates.enumerated() {
        for second in certificates[(index + 1)...] {
            let sameKey = first.subject == second.subject && first.publicKey == second.publicKey
            if sameKey && sanBytes(first) != sanBytes(second) { return true }
        }
    }
    return false
}

/// The SignedData fields of bytes `withDefiniteLengths` returned: certificates still in BER would be
/// dropped by `repeatsKeyUnderOtherNames`. Nil only for a blob the library refuses too.
private func signedDataFields(_ signatureBytes: [UInt8]) -> [ASN1Node]? {
    guard let root = try? BER.parse(signatureBytes),
        let contentInfo = constructedChildren(of: root), contentInfo.count == 2,
        let explicit = constructedChildren(of: contentInfo[1]), explicit.count == 1
    else {
        return nil
    }
    return constructedChildren(of: explicit[0])
}

private func sanBytes(_ cert: Certificate) -> ArraySlice<UInt8>? {
    cert.extensions[oid: .X509ExtensionID.subjectAlternativeName]?.value
}

/// Chain policy: RFC 5280 constraints, v3 issuers with certificate-signing key usage when present, and
/// every certificate but the anchor valid at `now`. No revocation; the anchor itself is not checked.
private struct ChainPolicy: VerifierPolicy {
    let now: Date
    // Dates are checked below, so the library's own check is off; swap it for `RFC5280Policy()` to use it.
    private let rfc5280 = RFC5280Policy.withValidityCheckDisabled()

    // Extended key usage is accepted unchecked; key usage is checked on issuers only.
    var verifyingCriticalExtensions: [ASN1ObjectIdentifier] {
        rfc5280.verifyingCriticalExtensions + [.X509ExtensionID.extendedKeyUsage]
    }

    func chainMeetsPolicyRequirements(chain: UnverifiedCertificateChain) async -> PolicyEvaluationResult {
        if case .failsToMeetPolicy(let reason) = rfc5280.chainMeetsPolicyRequirements(chain: chain) {
            return .failsToMeetPolicy(reason: reason)
        }
        let anchor = chain.count - 1
        for (index, cert) in chain.enumerated() where index < anchor {
            if now < cert.notValidBefore || now > cert.notValidAfter {
                return .failsToMeetPolicy(reason: "certificate is outside its validity period")
            }
            if index == 0 { continue }
            // Only v3 certificates can carry the basicConstraints an issuer needs.
            if cert.version != .v3 {
                return .failsToMeetPolicy(reason: "issuer is not a version 3 certificate")
            }
            switch Result(catching: { try cert.extensions.keyUsage }) {
            case .failure:
                return .failsToMeetPolicy(reason: "undecodable key usage on an issuer")
            case .success(let usage?) where !usage.keyCertSign:
                return .failsToMeetPolicy(reason: "issuer key usage does not allow certificate signing")
            case .success:
                break
            }
        }
        return .meetsPolicy
    }
}

/// Bridges the async library call to the blocking `parse()` contract. The caller may itself be a
/// cooperative-pool thread, so the work must not need that pool, or parallel callers deadlock.
private func runBlocking<T: Sendable>(_ operation: @escaping @Sendable () async -> T) -> T {
    let semaphore = DispatchSemaphore(value: 0)
    let box = ResultBox<T>()
    // Before iOS 18 a task cannot be pinned to a thread of its own: `Task.detached` uses the shared pool,
    // which suffices while callers run `parse` off the pool, as `PassParser` asks.
    if #available(macOS 15.0, iOS 18.0, *) {
        let task = Task(executorPreference: bridgeExecutor) {
            box.value = await operation()
            semaphore.signal()
        }
        semaphore.wait()
        _ = task
    } else {
        let runner = Thread {
            Task.detached(priority: .userInitiated) {
                box.value = await operation()
                semaphore.signal()
            }
        }
        runner.stackSize = 4 * 1024 * 1024
        runner.start()
        semaphore.wait()
    }
    return box.value!
}

/// One serial queue for all verifications: they are rare, short and CPU-bound.
@available(macOS 15.0, iOS 18.0, *)
private let bridgeExecutor = DispatchQueueTaskExecutor(label: "is.walt.passes.core.signature-bridge")

@available(macOS 15.0, iOS 18.0, *)
private final class DispatchQueueTaskExecutor: TaskExecutor, @unchecked Sendable {
    private let queue: DispatchQueue

    init(label: String) {
        queue = DispatchQueue(label: label)
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let unowned = UnownedJob(job)
        let executor = asUnownedTaskExecutor()
        queue.async {
            unowned.runSynchronously(on: executor)
        }
    }
}

private final class ResultBox<T>: @unchecked Sendable {
    var value: T?
}
