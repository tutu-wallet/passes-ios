import Foundation

/// Non-blocking poll. Wrapped in a sync function only because the compiler bans the call in async
/// contexts; with a `.now()` deadline it never actually blocks.
func tryTake(_ semaphore: DispatchSemaphore) -> Bool {
    semaphore.wait(timeout: .now()) == .success
}

/// Waits for up to `count` signals and returns how many arrived. It yields, as a blocking poll would starve
/// the tasks it waits for; the bound is wide since the whole suite shares the pool on a machine of few cores.
func awaitSignals(_ semaphore: DispatchSemaphore, upTo count: Int, seconds: Double = 120) async -> Int {
    let deadline = Date().addingTimeInterval(seconds)
    var seen = 0
    while seen < count, Date() < deadline {
        if tryTake(semaphore) {
            seen += 1
        } else {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
    return seen
}
