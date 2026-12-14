import Foundation

/// A pass with the status and the exact archive bytes of the one parse that produced all three.
/// Only the parser makes one, so storage cannot be handed a status or bytes from another file.
public struct ParsedPass: Sendable, Equatable {
    public let pass: Pass
    public let signatureStatus: SignatureStatus
    /// The whole `.pkpass` as received, including anything the parser ignores.
    public let archiveBytes: Data

    /// For the parser and for tests. App code that imports this SPI breaks the guarantee above.
    @_spi(Testing)
    public init(pass: Pass, signatureStatus: SignatureStatus, archiveBytes: Data) {
        self.pass = pass
        self.signatureStatus = signatureStatus
        self.archiveBytes = archiveBytes
    }
}
