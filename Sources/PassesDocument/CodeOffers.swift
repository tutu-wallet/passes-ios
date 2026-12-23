import PassesCore

/// What the host is offered of the decoder's reading: no code that could not be drawn
/// once saved.
func offerOf(_ read: BarcodeDecodeResult) -> CodeOffer {
    switch read {
    case .decodedBarcode(let payload, let format):
        return canBeDrawn(payload: payload, format: format)
            ? .found(payload: payload, format: format) : .none(.cannotBeDrawn)
    case .noBarcodeFound:
        return .none(.noCodeFound)
    case .decodeFailed(let reason):
        return .none(.failed(reason: reason))
    }
}

/// Threat model C4: a scan-size surface draws only a card the validator built, and only
/// if the encoder holds it.
private func canBeDrawn(payload: String, format: ScannableFormat) -> Bool {
    let result = ScannableCardInputValidator.validate(
        input: ScannableCardCreateInput(payload: payload, format: format, label: "code"),
        id: ScannableCardId("unsaved"), createdAt: PassInstant(epochMillis: 0))
    guard case .success(let card) = result,
        case .success = BarcodeEncoder.encode(payload: card.payload, format: card.format)
    else { return false }
    return true
}
