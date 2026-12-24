import Foundation
import PassesCore

/// Formatters take milliseconds to build, so the last 64 used are kept. One lock covers lookup, build and
/// use, so no formatter is ever used by two threads at once.
final class FormatterCache: @unchecked Sendable {
    /// Room for every format one locale can need, in one zone and GMT.
    static let capacity = 64
    static let shared = FormatterCache()

    enum Key: Hashable {
        case date(locale: String, dateStyle: DateStyle, timeStyle: DateStyle, zone: String)
        case relative(locale: String)
        case number(locale: String, style: NumberStyle)
        case currency(locale: String, code: String)
    }

    private let lock = NSLock()
    private var entries: [Key: (formatter: AnyObject, used: UInt64)] = [:]
    private var clock: UInt64 = 0
    private var built = 0

    /// Formatters built so far.
    var builds: Int { lock.withLock { built } }
    var count: Int { lock.withLock { entries.count } }

    /// `body` with the formatter for `key`, built first if it is not held. `body` must not call back in.
    func use<F: AnyObject, Result>(_ key: Key, build: () -> F, _ body: (F) -> Result) -> Result {
        lock.withLock {
            clock += 1
            if let formatter = entries[key]?.formatter as? F {
                entries[key]?.used = clock
                return body(formatter)
            }
            if entries.count >= Self.capacity, let eldest = entries.min(by: { $0.value.used < $1.value.used }) {
                entries[eldest.key] = nil
            }
            let formatter = build()
            built += 1
            entries[key] = (formatter, clock)
            return body(formatter)
        }
    }
}
