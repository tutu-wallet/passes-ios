import CryptoKit
import Foundation

/// What `BoundedImage` decoded or refused, up to `maxBytes` of pixels; only clearing is public.
/// Hoist one per list or detail screen; clear it once a deleted entry's row and removal sheet are both gone.
public final class PassImageCache: Sendable {
    /// 32 MiB: about fifty images filling a 342 x 442 px box.
    public static let defaultMaxBytes = 32 * 1024 * 1024

    // Keeps entries that hold no pixels, such as refusals, bounded in number.
    static let entryOverheadBytes = 1024

    private let entries: ByteBoundedLru<Key, PassImage>

    public init(maxBytes: Int = PassImageCache.defaultMaxBytes) {
        entries = ByteBoundedLru(maxBytes: maxBytes) { _, image in
            guard case .decoded(let decoded) = image else { return Self.entryOverheadBytes }
            return decoded.bytesPerRow * decoded.height + Self.entryOverheadBytes
        }
    }

    /// Drops every entry, and the result of any decode under way. A live view keeps the image it holds.
    public func clear() { entries.clear() }

    func lookup(_ bytes: Data, bounds: ImageRenderBounds) -> Lookup {
        Lookup(entries: entries, key: Key(bytes, bounds))
    }

    /// One image at one bounds, hashed once. A `clear` after it is taken drops what it would keep.
    struct Lookup: Sendable {
        private let entries: ByteBoundedLru<Key, PassImage>
        private let key: Key
        private let generation: Int

        fileprivate init(entries: ByteBoundedLru<Key, PassImage>, key: Key) {
            self.entries = entries
            self.key = key
            generation = entries.generation
        }

        func cached() -> PassImage? { entries.value(for: key) }

        /// Keeps `image`, or returns the result already held, so every caller shares one.
        func keep(_ image: PassImage) -> PassImage {
            entries.putIfAbsent(image, for: key, since: generation) ?? image
        }
    }

    // The image bytes are not held: their SHA-256 stands for them.
    fileprivate struct Key: Hashable, Sendable {
        let digest: SHA256.Digest
        let maxWidthPx: Int
        let maxHeightPx: Int

        init(_ bytes: Data, _ bounds: ImageRenderBounds) {
            digest = SHA256.hash(data: bytes)
            maxWidthPx = bounds.maxWidthPx
            maxHeightPx = bounds.maxHeightPx
        }
    }
}
