import Foundation

/// Threads of its own for pass image decodes, so that a wait holds neither the main actor nor a thread of
/// the concurrency pool. Each decode holds its output twice, so few run at once.
final class PassImageDecodeLanes: Sendable {
    static let parallelism = 2
    static let shared = PassImageDecodeLanes()

    let queue: OperationQueue

    init() {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = Self.parallelism
        queue.qualityOfService = .userInitiated
        self.queue = queue
    }

    /// `work`'s result, or `nil` as soon as the caller is cancelled. Work that has not started then never does.
    func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T? {
        let waiter = Waiter<T>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let operation = BlockOperation { waiter.resume(work()) }
                if waiter.wait(continuation, for: operation) { queue.addOperation(operation) }
            }
        } onCancel: {
            waiter.cancel()
        }
    }
}

/// Resumes one continuation once, from the work or from the cancellation, whichever is first.
private final class Waiter<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T?, Never>?
    private var operation: Operation?
    private var cancelled = false

    /// False when already cancelled; the caller is then resumed and the operation must not be queued.
    func wait(_ continuation: CheckedContinuation<T?, Never>, for operation: Operation) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if cancelled {
            continuation.resume(returning: nil)
            return false
        }
        self.continuation = continuation
        self.operation = operation
        return true
    }

    func resume(_ value: T?) {
        lock.lock()
        defer { lock.unlock() }
        continuation?.resume(returning: value)
        continuation = nil
        operation = nil
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let queued = operation
        lock.unlock()
        queued?.cancel()
        resume(nil)
    }
}
