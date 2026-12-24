import CoreGraphics
import Foundation
import PassesCore
import Testing

@testable import PassesUI

private let bounds = ImageRenderBounds(maxWidthPx: 100, maxHeightPx: 100)

// Not a PNG, so the decode refuses it from the header.
private func bytes(_ seed: Int) -> Data { Data(repeating: UInt8(seed), count: 16) }

private let refused = PassImage.refused(.notPng)

private func square(_ side: Int) throws -> CGImage {
    let context = try #require(
        CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    return try #require(context.makeImage())
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int] = []

    func add(_ value: Int) { lock.withLock { values.append(value) } }

    var all: [Int] { lock.withLock { values } }
}

private func request(_ seed: Int, _ cache: PassImageCache?) -> PassImageRequest {
    let lookup = cache?.lookup(bytes(seed), bounds: bounds)
    return PassImageRequest(id: 1, bytes: bytes(seed), bounds: bounds, lookup: lookup, cached: lookup?.cached())
}

private func isKept(_ cache: PassImageCache, _ seed: Int) -> Bool {
    cache.lookup(bytes(seed), bounds: bounds).cached() != nil
}

/// A decode that reports its start and holds its thread until the gate opens.
private struct GatedDecode {
    let started: AsyncStream<Int>
    let gate = DispatchSemaphore(value: 0)
    let decode: @Sendable (Data, ImageRenderBounds) -> PassImage

    init() {
        let (stream, continuation) = AsyncStream<Int>.makeStream()
        let gate = gate
        started = stream
        decode = { bytes, _ in
            continuation.yield(Int(bytes.first ?? 0))
            // The timeout only ends a failing test; a loaded test run can take seconds to open the gate.
            _ = gate.wait(timeout: .now() + 60)
            return refused
        }
    }
}

extension PassImageDecodeLanes {
    /// Work queued or running.
    fileprivate var operationCount: Int { queue.operationCount }

    /// Returns once nothing is queued or running.
    fileprivate func drain() async {
        await withCheckedContinuation { continuation in queue.addBarrierBlock { continuation.resume() } }
    }
}

@Suite("PassImageCache")
struct PassImageCacheTests {
    @Test func aCachedImageIsNotDecodedAgain() async {
        let cache = PassImageCache()
        let decodes = Counter()
        for _ in 0..<2 {
            _ = await loadPassImage(request(1, cache)) { _, _ in
                decodes.add(1)
                return refused
            }
        }
        #expect(decodes.all.count == 1)
    }

    @Test func theSameBytesAtOtherBoundsAreAnotherEntry() {
        let cache = PassImageCache()
        _ = cache.lookup(bytes(1), bounds: bounds).keep(refused)
        #expect(cache.lookup(bytes(1), bounds: .default).cached() == nil)
        let equal = ImageRenderBounds(maxWidthPx: 100, maxHeightPx: 100)
        #expect(cache.lookup(Data(Array(bytes(1))), bounds: equal).cached() != nil)
    }

    @Test func bytesThatDifferOnlyNearTheEndAreAnotherEntry() {
        let cache = PassImageCache()
        var long = Data(repeating: 1, count: 4096)
        _ = cache.lookup(long, bounds: bounds).keep(refused)
        long[4000] = 2
        #expect(cache.lookup(long, bounds: bounds).cached() == nil)
    }

    @Test func theFirstResultKeptIsShared() throws {
        let cache = PassImageCache()
        let first = cache.lookup(bytes(1), bounds: bounds)
        let second = cache.lookup(bytes(1), bounds: bounds)
        let image = try square(2)
        _ = first.keep(.decoded(image))
        guard case .decoded(let shared) = second.keep(.decoded(try square(2))) else { return }
        #expect(shared === image)
    }

    @Test func decodedPixelsCountAgainstTheBudgetAndImageBytesDoNot() throws {
        let image = try square(100)
        let weight = image.bytesPerRow * image.height + PassImageCache.entryOverheadBytes
        for (budget, kept) in [(weight - 1, false), (weight, true)] {
            let cache = PassImageCache(maxBytes: budget)
            _ = cache.lookup(Data(count: 1 << 16), bounds: bounds).keep(.decoded(image))
            #expect((cache.lookup(Data(count: 1 << 16), bounds: bounds).cached() != nil) == kept)
        }
    }

    @Test func theLeastRecentlyUsedEntryIsDroppedFirst() {
        let cache = PassImageCache(maxBytes: 3 * PassImageCache.entryOverheadBytes)
        for seed in 1...3 { _ = cache.lookup(bytes(seed), bounds: bounds).keep(refused) }
        #expect(isKept(cache, 1))
        _ = cache.lookup(bytes(4), bounds: bounds).keep(refused)
        #expect([1, 2, 3, 4].map { isKept(cache, $0) } == [true, false, true, true])
        for seed in 5...12 { _ = cache.lookup(bytes(seed), bounds: bounds).keep(refused) }
        #expect((1...12).filter { isKept(cache, $0) } == [10, 11, 12])
    }

    @Test func clearDropsEveryEntryAndWhatAnEarlierLookupWouldKeep() {
        let cache = PassImageCache()
        _ = cache.lookup(bytes(1), bounds: bounds).keep(refused)
        let earlier = cache.lookup(bytes(2), bounds: bounds)
        cache.clear()
        _ = earlier.keep(refused)
        #expect(!isKept(cache, 1) && !isKept(cache, 2))
        _ = cache.lookup(bytes(3), bounds: bounds).keep(refused)
        #expect(isKept(cache, 3))
    }

    @Test func aDecodeThatStartedIsKeptWhenItsCallerLeaves() async {
        let cache = PassImageCache()
        let lanes = PassImageDecodeLanes()
        let decode = GatedDecode()
        let asked = request(1, cache)
        let caller = Task { await loadPassImage(asked, lanes: lanes, decode: decode.decode) }
        for await _ in decode.started { break }
        caller.cancel()
        // The caller is back while the decode still holds its lane.
        #expect(await caller.value == nil)
        decode.gate.signal()
        await lanes.drain()
        #expect(isKept(cache, 1))
    }

    @Test func aQueuedLoadCancelledReturnsAtOnceAndNeverDecodes() async {
        let cache = PassImageCache()
        let lanes = PassImageDecodeLanes()
        let decode = GatedDecode()
        let running = [1, 2].map { seed in
            let asked = request(seed, cache)
            return Task { await loadPassImage(asked, lanes: lanes, decode: decode.decode) }
        }
        var started = decode.started.makeAsyncIterator()
        _ = await started.next()
        _ = await started.next()
        let asked = request(3, cache)
        let waiting = Task { await loadPassImage(asked, lanes: lanes, decode: decode.decode) }
        while lanes.operationCount < 3 { await Task.yield() }
        waiting.cancel()
        // Both lanes are still held, so this returns only if cancelling does not wait for one.
        #expect(await waiting.value == nil)
        #expect(!isKept(cache, 1) && !isKept(cache, 2))
        for _ in 0..<3 { decode.gate.signal() }
        for task in running { _ = await task.value }
        await lanes.drain()
        #expect(!isKept(cache, 3))
    }

    @Test func bothLanesAreUsedAtOnce() async {
        let lanes = PassImageDecodeLanes()
        let arrived = [DispatchSemaphore(value: 0), DispatchSemaphore(value: 0)]
        let met = await withTaskGroup(of: Bool?.self) { group in
            for lane in 0..<2 {
                group.addTask {
                    await lanes.run {
                        arrived[lane].signal()
                        // Succeeds only while the other one is running too.
                        return arrived[1 - lane].wait(timeout: .now() + 10) == .success
                    }
                }
            }
            return await group.reduce(into: []) { $0.append($1 ?? false) }
        }
        #expect(met == [true, true])
    }

    @Test func aClearDuringALoadKeepsNothing() async {
        let cache = PassImageCache()
        let lanes = PassImageDecodeLanes()
        let decode = GatedDecode()
        let asked = request(1, cache)
        let caller = Task { await loadPassImage(asked, lanes: lanes, decode: decode.decode) }
        for await _ in decode.started { break }
        cache.clear()
        decode.gate.signal()
        #expect(await caller.value != nil)
        #expect(!isKept(cache, 1))
    }

    @Test func decodesRunAtMostTwoAtATime() async {
        let lanes = PassImageDecodeLanes()
        let running = Counter()
        let peaks = Counter()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<64 {
                group.addTask {
                    _ = await lanes.run {
                        running.add(1)
                        peaks.add(running.all.reduce(0, +))
                        _ = (0..<20_000).reduce(0, &+)
                        running.add(-1)
                    }
                }
            }
        }
        #expect(PassImageDecodeLanes.parallelism == 2)
        #expect(peaks.all.count == 64 && peaks.all.allSatisfy { $0 <= 2 })
    }

    @Test @MainActor func theSameInputsKeepOneRequestSoTheKeyIsHashedOnce() {
        let cache = PassImageCache()
        let slot = PassImageSlot()
        let first = slot.request(bytes(1), bounds: bounds, cache: cache)
        #expect(slot.request(bytes(1), bounds: bounds, cache: cache).id == first.id)
        let others = [
            slot.request(bytes(2), bounds: bounds, cache: cache).id,
            slot.request(bytes(2), bounds: .default, cache: cache).id,
            slot.request(bytes(2), bounds: .default, cache: PassImageCache()).id,
            slot.request(bytes(2), bounds: .default, cache: nil).id,
        ]
        #expect(others == [2, 3, 4, 5].map { first.id - 1 + $0 })
    }

    @Test @MainActor func theImageLoadedForOtherBytesIsNeverShown() throws {
        let slot = PassImageSlot()
        let first = slot.request(bytes(1), bounds: bounds, cache: nil)
        let loaded = (request: first.id, image: refused)
        #expect(first.held(loaded) != nil)
        #expect(slot.request(bytes(2), bounds: bounds, cache: nil).held(loaded) == nil)
    }

    @Test @MainActor func aRefusalIsReportedOnEachAppearanceFromTheCacheOrNot() async {
        let cache = PassImageCache()
        // The bytes decode to notPng, so a report of exceedsArea can only come from the cache.
        _ = cache.lookup(bytes(1), bounds: bounds).keep(.refused(.exceedsArea))
        let reports = Reports()
        let cached = request(1, cache)
        for _ in 0..<2 { _ = await showPassImage(cached, held: cached.cached, telemetry: reports) }
        let fresh = request(2, nil)
        let loaded = await showPassImage(fresh, held: fresh.cached, telemetry: reports)
        _ = await showPassImage(fresh, held: loaded, telemetry: reports)
        #expect(reports.reasons == [.exceedsArea, .exceedsArea, .notPng, .notPng])
    }
}

private final class Reports: UiTelemetryGuard, @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [ImageDecodeRejection] = []

    var reasons: [ImageDecodeRejection] { lock.withLock { seen } }

    func onImageDecodeRejected(reason: ImageDecodeRejection) { lock.withLock { seen.append(reason) } }
    func onPassRendered(type: PassType, signatureBand: SignatureBand) {}
    func onPassBackOpened(type: PassType) {}
    func onSecuritySheetShown(intentKind: SecurityIntentKind, type: PassType) {}
    func onSecuritySheetConfirmed(intentKind: SecurityIntentKind, type: PassType) {}
    func onSecuritySheetDismissed(intentKind: SecurityIntentKind, type: PassType) {}
    func onImportRejected(kind: ParseFailureKind) {}
    func onImportConfirmShown(type: PassType, signatureBand: SignatureBand) {}
    func onImportConfirmed(type: PassType, signatureBand: SignatureBand) {}
    func onImportDismissed(type: PassType, signatureBand: SignatureBand) {}
    func onBarcodeCreateGateShown(kind: BarcodeCreateKind) {}
    func onBarcodeCreateGateConfirmed(kind: BarcodeCreateKind) {}
    func onBarcodeCreateGateDismissed(kind: BarcodeCreateKind) {}
}
