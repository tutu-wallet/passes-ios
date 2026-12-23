import Foundation
import SwiftASN1
@_spi(CMS) @_spi(DisableValidityCheck) import X509

/// Outcome of running `verifySignature` over a detached PKCS#7 / CMS signature blob and the
/// manifest bytes it claims to sign. Internal only; the parser-glue layer lifts a `failed` into
/// the right `ParseResult` arm and an `ok` into `ParseResult.success` with the `SignatureStatus`.
/// This layer never produces `.unsigned` - that comes from the glue layer when the `signature`
/// archive entry is absent.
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

/// **Test seam - DO NOT call from production.** Verifies against caller-supplied anchors so the
/// synthesized chains tests build can reach a stand-in root (Apple's WWDR key is unavailable to
/// tests). The `ForTesting` suffix is the flag.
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

/// Recovers a pass whose `signedAttrs` were signed unsorted, or returns nil to leave the strict
/// path's verdict standing. Confirm-only: returning nil rather than a `TamperReason` of its own is
/// what stops the fallback relabelling a rejection it cannot overturn.
/// See `docs/CMS_WIRE_ORDER_SIGNEDATTRS.md`.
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

/// Maps swift-certificates' free-text `invalidCMSBlock` reason onto a `TamperReason`. The reason
/// strings come from `CMSOperations.swift`; matched on stable substrings rather than exact text
/// so a phrasing tweak in a future swift-certificates release degrades to `signatureCryptoFailure`
/// rather than crashing.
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
    guard let signedData = signedDataAsVerified(signatureBytes) else { return [] }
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

/// The SignedData fields as `CMS.isValidSignature` reads them: parsed as BER, then re-encoded to
/// definite lengths. Nil only for a blob the library refuses too.
private func signedDataAsVerified(_ signatureBytes: [UInt8]) -> [ASN1Node]? {
    guard let root = try? BER.parse(signatureBytes),
        let contentInfo = constructedChildren(of: root), contentInfo.count == 2,
        let explicit = constructedChildren(of: contentInfo[1]), explicit.count == 1
    else {
        return nil
    }
    var serializer = DER.Serializer()
    serializer.serialize(explicit[0])
    guard let signedData = try? BER.parse(serializer.serializedBytes) else { return nil }
    return constructedChildren(of: signedData)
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

/// Bridges the async `CMS.isValidSignature` to the synchronous, CPU-bound `parse()` contract.
///
/// **Why this shape.** A naive "spawn a Task, block the caller on a semaphore" bridge deadlocks
/// when the caller is itself running on a Swift-concurrency cooperative-pool thread (e.g. an
/// `async` test, or a `Task`-driven UI call): the blocked pool thread cannot run the very Task it
/// is waiting on, and under parallel callers every pool thread can end up blocked with no thread
/// left to make progress. We saw exactly that deadlock under `swift test`'s parallel suites.
///
/// The fix routes the async work through `nonisolated` unstructured concurrency on a *dedicated*
/// thread and blocks a private dispatch worker (never the caller's pool thread): the caller
/// blocks a `DispatchSemaphore` while a fresh `Thread` runs a `Task` to completion. The Task uses
/// the shared executor, but because the blocking happens on threads we own (the dispatch worker /
/// the dedicated thread), no cooperative-pool thread is ever parked, so the executor always has
/// threads free to drive the Task. Serializing through `bridgeQueue` bounds the number of
/// concurrent dedicated threads to one, keeping the cost predictable. `parse()` is documented as
/// blocking / off-main, so paying one serialized hop per signature verification is acceptable.
private func runBlocking<T: Sendable>(_ operation: @escaping @Sendable () async -> T) -> T {
    let semaphore = DispatchSemaphore(value: 0)
    let box = ResultBox<T>()
    // The caller blocks on `semaphore` from whatever thread it is on - frequently a Swift-
    // concurrency cooperative-pool thread (an `async` test under `swift test`'s parallel suites,
    // or a `Task`-driven UI call). A naive `Task.detached` + block deadlocks there: the parked
    // pool thread cannot run the Task it is waiting on, and parallel callers can park every pool
    // thread at once with nothing left to make progress.
    //
    // On macOS 15 / iOS 18+ we pin the Task to a dedicated single-thread `TaskExecutor`, so the
    // work never touches the (possibly saturated) cooperative pool. On older OSes that API is
    // unavailable; fall back to a dedicated OS `Thread` whose `Task.detached` uses the shared
    // pool - sufficient there because production callers run `parse` off a thread they own (per
    // the `PassParser` contract) rather than parking the whole pool.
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

/// Dedicated single-thread `TaskExecutor` used only by `runBlocking` (macOS 15 / iOS 18+).
/// Backed by a serial `DispatchQueue`, so signature verifications run one-at-a-time on a thread
/// we own, never on the shared cooperative pool. Shared (one queue) because pkpass parsing is
/// infrequent and the work is CPU-bound and short.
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
