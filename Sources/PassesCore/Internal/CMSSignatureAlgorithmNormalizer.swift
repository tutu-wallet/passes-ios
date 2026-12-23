import Foundation
import SwiftASN1

/// `signatureBytes` with minimal definite lengths throughout, as DER writes them. DER itself, and bytes
/// the library cannot parse either, come back as they are.
func withDefiniteLengths(_ signatureBytes: [UInt8]) -> [UInt8] {
    guard (try? DER.parse(signatureBytes)) == nil, let root = try? BER.parse(signatureBytes) else {
        return signatureBytes
    }
    var serializer = DER.Serializer()
    serializer.serialize(root)
    return serializer.serializedBytes
}

/// Rewrites the encodings the library refuses and leaves any other blob as it is. No signature covers
/// what is rewritten. See docs/CMS_WIRE_ORDER_SIGNEDATTRS.md, "The algorithm pre-pass".
func normalizeCMSSignatureAlgorithm(_ signatureBytes: [UInt8]) -> [UInt8] {
    guard let cms = CMSStructure(signatureBytes: signatureBytes),
        let digestOID = leadingOID(of: cms.digestAlgorithm)
    else {
        return signatureBytes
    }

    let combinedRSA = combinedRSARewrite(cms, digestOID: digestOID)
    let parameters = digestParameterRewrite(cms, digestOID: digestOID)
    let certificates = certificateSort(cms)
    guard combinedRSA != nil || parameters.isNeeded || certificates != nil else { return signatureBytes }

    let normalized = try? cms.reserialized(
        digestAlgorithms: parameters.declared
            ? {
                try serializeAlgorithmIdentifier(
                    digestOID, nullParameters: parameters.nullParameters, into: &$0)
            }
            : nil,
        certificates: certificates
    ) { signerInfo in
        for (index, field) in cms.signerInfoFields.enumerated() {
            if index == CMSStructure.digestAlgorithmIndex, parameters.signerInfo {
                try serializeAlgorithmIdentifier(
                    digestOID, nullParameters: parameters.nullParameters, into: &signerInfo)
            } else if index == cms.signatureAlgorithmIndex, let combinedRSA {
                try serializeAlgorithmIdentifier(combinedRSA, into: &signerInfo)
            } else {
                signerInfo.serialize(field)
            }
        }
    }
    return normalized ?? signatureBytes
}

/// The embedded certificates in ascending order of their encodings, or nil when they already are.
private func certificateSort(_ cms: CMSStructure) -> [ASN1Node]? {
    guard let certificates = cms.certificates else { return nil }
    let sorted = certificates.sorted { $0.encodedBytes.lexicographicallyPrecedes($1.encodedBytes) }
    return sorted.elementsEqual(certificates) { $0.encodedBytes == $1.encodedBytes } ? nil : sorted
}

/// The combined RSA OID to substitute for a bare `rsaEncryption` `signatureAlgorithm`, or nil if the
/// signer does not have that shape.
private func combinedRSARewrite(
    _ cms: CMSStructure,
    digestOID: ASN1ObjectIdentifier
) -> ASN1ObjectIdentifier? {
    guard let signatureAlgorithm = cms.signatureAlgorithm,
        leadingOID(of: signatureAlgorithm) == CMSOID.rsaEncryption
    else {
        return nil
    }
    return CMSOID.combinedRSA(forDigest: digestOID)
}

/// Which of the two levels carrying a `digestAlgorithm` need re-encoding, and to what. The levels
/// are independent: all four combinations of absent / NULL are legal DER.
private struct DigestParameterRewrite {
    /// The encoding the library derives for this digest: NULL for SHA-1, absent for SHA-2.
    let nullParameters: Bool
    let signerInfo: Bool
    let declared: Bool

    static let none = DigestParameterRewrite(nullParameters: false, signerInfo: false, declared: false)
    var isNeeded: Bool { signerInfo || declared }
}

/// Both levels must end up in the derived encoding, since the library checks each. Only a one-member SET
/// for the same digest is rewritten, which cannot upset its order.
private func digestParameterRewrite(
    _ cms: CMSStructure,
    digestOID: ASN1ObjectIdentifier
) -> DigestParameterRewrite {
    guard CMSOID.knownDigests.contains(digestOID),
        let declared = cms.declaredDigestAlgorithms, declared.count == 1,
        leadingOID(of: declared[0]) == digestOID
    else {
        return .none
    }
    let nullParameters = digestOID == CMSOID.sha1
    return DigestParameterRewrite(
        nullParameters: nullParameters,
        signerInfo: parametersDiffer(in: cms.digestAlgorithm, fromNull: nullParameters),
        declared: parametersDiffer(in: declared[0], fromNull: nullParameters)
    )
}

/// True when the identifier carries the opposite encoding from the one wanted. Only
/// `SEQUENCE { oid }` and `SEQUENCE { oid, NULL }` qualify; any other parameters are left alone.
private func parametersDiffer(in algorithmIdentifier: ASN1Node, fromNull wantsNull: Bool) -> Bool {
    guard let fields = constructedChildren(of: algorithmIdentifier) else { return false }
    switch fields.count {
    case 1: return wantsNull
    case 2: return !wantsNull && fields[1].identifier == .null
    default: return false
    }
}
