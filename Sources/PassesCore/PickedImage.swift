/// One image `pickImage` chose: its bytes, and the `role` that says which resolution they are.
public struct PickedImage: Sendable, Equatable {
    public let role: ImageRole
    public let bytes: ImageBytes

    public init(role: ImageRole, bytes: ImageBytes) {
        self.role = role
        self.bytes = bytes
    }
}

extension Pass {
    /// The image of `kind` for `locale` at `density` (1 is `@1x`), or nil: a top-level image before localized ones,
    /// then the `resolveLocalizedStrings` chain, then the smallest scale at or above `density`, else the largest.
    public func pickImage(kind: ImageKind, locale: PassLocale, density: Double) -> PickedImage? {
        var variants = images.filter { $0.key.kind == kind }
        if variants.isEmpty {
            let carrying = localizedImages.mapValues { $0.filter { $0.key.kind == kind } }.filter { !$0.value.isEmpty }
            variants = PassLocale.pick(from: carrying.keys, preferred: locale).flatMap { carrying[$0] } ?? [:]
        }
        // NaN compares false, so it reads as 1.
        let wanted = density > 2 ? 3 : density > 1 ? 2 : 1
        let byScale = variants.sorted { $0.key.scale < $1.key.scale }
        let chosen = byScale.first { $0.key.scale >= wanted } ?? byScale.last
        return chosen.map { PickedImage(role: $0.key, bytes: $0.value) }
    }
}
