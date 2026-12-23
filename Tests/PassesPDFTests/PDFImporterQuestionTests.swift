import CoreGraphics
import Foundation
import PassesPDFCore
import Testing

@testable import PassesPDF

private struct HostCrashed: Error {}

private typealias PersistHook = @Sendable (String, Data, Int, Data, [StoredPageRaster]) async throws -> Void

private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [String] = []
    private var _preview: CGImage?
    private var _clock: Int64 = 0

    var events: [String] { syncLocked(lock) { _events } }
    var preview: CGImage? { syncLocked(lock) { _preview } }
    var clock: Int64 { syncLocked(lock) { _clock } }
    func record(_ event: String) { syncLocked(lock) { _events.append(event) } }
    func keep(_ preview: CGImage) { syncLocked(lock) { _preview = preview } }
    func advance(_ millis: Int64) { syncLocked(lock) { _clock += millis } }
}

private final class DurationTelemetry: DocumentTelemetryGuard, @unchecked Sendable {
    private let lock = NSLock()
    private var _durations: [Int64] = []

    var durations: [Int64] { syncLocked(lock) { _durations } }
    func onImportStarted() {}
    func onImportSucceeded(event: DocumentImportSucceededEvent) {
        syncLocked(lock) { _durations.append(event.durationMillis) }
    }
    func onImportFailed(event: DocumentImportFailedEvent) {
        syncLocked(lock) { _durations.append(event.durationMillis) }
    }
    func onConsumerRenderFailed(reason: ConsumerRenderFailure) {}
}

/// The importer's question, which only `PassesDocument` asks.
@Suite("PDFImporter question")
struct PDFImporterQuestionTests {

    private static func factory(
        width: Int = 2000, height: Int = 1000, pages: Int = 2
    ) -> RecordingSessionFactory {
        let page = RenderResult.ok(
            pixels: Data(repeating: 0xFF, count: width * height * 4), widthPx: width,
            heightPx: height, pageAspect: Float(width) / Float(height))
        return RecordingSessionFactory(
            binder: StaticBinder(probeResult: .ok(pageCount: pages), renderResult: page))
    }

    @Test func asksOnceAfterRenderingWithTheSessionClosedAndStoresTheAnswer() async throws {
        let factory = Self.factory()
        let asked = Asked()
        let result = try await makeTestImporter(sessionFactory: factory).import(
            source: .data(TestFixtures.validPDFBytes), displayLabel: "Suggested",
            confirm: { pages, preview in
                asked.record("asked:\(pages):closed=\(factory.lastSession?.closed == true)")
                asked.keep(preview)
                return "Chosen"
            },
            persist: { label, _, _, _, rasters in asked.record("stored:\(label):\(rasters.count)") })

        #expect(asked.events == ["asked:2:closed=true", "stored:Chosen:2"])
        guard case .imported(let doc) = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        #expect(doc.displayLabel == "Chosen")
        // Page 0's 2000 x 1000 raster, fitted into the upright box.
        #expect(asked.preview?.width == 1536)
        #expect(asked.preview?.height == 768)
    }

    @Test func aSmallPageIsNeverEnlarged() async throws {
        let asked = Asked()
        _ = try await makeTestImporter(sessionFactory: Self.factory(width: 30, height: 40)).import(
            source: .data(TestFixtures.validPDFBytes), displayLabel: "x",
            confirm: { _, preview in
                asked.keep(preview)
                return "x"
            },
            persist: { _, _, _, _, _ in })
        #expect(asked.preview?.width == 30)
        #expect(asked.preview?.height == 40)
    }

    @Test func thePreviewCostsNoRenderOfItsOwn() async throws {
        let binder = RenderCountingBinder()
        _ = try await makeTestImporter(sessionFactory: RecordingSessionFactory(binder: binder))
            .import(
                source: .data(TestFixtures.validPDFBytes), displayLabel: "x",
                confirm: { _, _ in "x" }, persist: { _, _, _, _, _ in })
        // The thumbnail, then one raster per page.
        #expect(binder.renders == ["render", "fitted:0", "fitted:1"])
    }

    @Test func aRejectionIsNeverAskedAbout() async throws {
        let factory = RecordingSessionFactory(
            binder: StaticBinder(probeResult: .rejected(kind: .encrypted)))
        let result = try await makeTestImporter(sessionFactory: factory).import(
            source: .data(TestFixtures.validPDFBytes), displayLabel: "x",
            confirm: { _, _ in
                Issue.record("asked about a rejected file")
                return "x"
            },
            persist: { _, _, _, _, _ in Issue.record("stored a rejected file") })
        #expect(result == .rejected(kind: .encrypted))
    }

    @Test func thePreviewIsPageZeros() async throws {
        let asked = Asked()
        _ = try await makeTestImporter(
            sessionFactory: RecordingSessionFactory(binder: PagedBinder())
        ).import(
            source: .data(TestFixtures.validPDFBytes), displayLabel: "x",
            confirm: { _, preview in
                asked.keep(preview)
                return "x"
            },
            persist: { _, _, _, _, _ in })
        #expect(asked.preview?.width == 40)
        #expect(asked.preview?.height == 60)
    }

    @Test func aPageFailingLateInThePassIsNeverAskedAbout() async throws {
        let factory = RecordingSessionFactory(binder: PagedBinder(failingPage: 2))
        let result = try await makeTestImporter(sessionFactory: factory).import(
            source: .data(TestFixtures.validPDFBytes), displayLabel: "x",
            confirm: { _, _ in
                Issue.record("asked about a rejected file")
                return "x"
            },
            persist: { _, _, _, _, _ in Issue.record("stored a rejected file") })
        #expect(result == .rejected(kind: .rendererFailed))
    }

    /// Cancelled from the thumbnail render, a page render, and after the last page.
    @Test(arguments: PagedBinder.Cancel.allCases, [true, false])
    func aTaskCancelledWhileRenderingIsNeverAskedAndStoresNothing(
        at point: PagedBinder.Cancel, asks: Bool
    ) async {
        let task = Task {
            let importer = makeTestImporter(
                sessionFactory: RecordingSessionFactory(binder: PagedBinder(cancels: point)))
            let persist: PersistHook = { _, _, _, _, _ in Issue.record("stored a cancelled import") }
            guard asks else {
                return try await (importer as any PDFImporter).import(
                    source: .data(TestFixtures.validPDFBytes), displayLabel: "x", persist: persist)
            }
            return try await importer.import(
                source: .data(TestFixtures.validPDFBytes), displayLabel: "x",
                confirm: { _, _ in
                    Issue.record("asked about a cancelled import")
                    return "x"
                },
                persist: persist)
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func aCancelledTaskRendersNoFurtherPage() async {
        let binder = PagedBinder(cancels: .firstPage)
        let task = Task {
            try await makeTestImporter(sessionFactory: RecordingSessionFactory(binder: binder))
                .import(
                    source: .data(TestFixtures.validPDFBytes), displayLabel: "x",
                    persist: { _, _, _, _, _ in })
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(binder.pagesRendered == [0])
    }

    /// Three pages of 4 encoded bytes each.
    @Test func rastersOverTheStorageTotalAreRejectedBeforeAskingAndEndThePass() async throws {
        let binder = PagedBinder()
        let result = try await makeTestImporter(
            sessionFactory: RecordingSessionFactory(binder: binder), maxTotalRasterBytes: 7
        ).import(
            source: .data(TestFixtures.validPDFBytes), displayLabel: "x",
            confirm: { _, _ in
                Issue.record("asked about a set storage would refuse")
                return "x"
            },
            persist: { _, _, _, _, _ in Issue.record("stored a set over the total") })
        #expect(result == .rejected(kind: .oversizedAtImport))
        #expect(binder.pagesRendered == [0, 1])
    }

    @Test func rastersAtTheStorageTotalAreAccepted() async throws {
        let result = try await makeTestImporter(
            sessionFactory: RecordingSessionFactory(binder: PagedBinder()), maxTotalRasterBytes: 12
        ).import(
            source: .data(TestFixtures.validPDFBytes), displayLabel: "x",
            persist: { _, _, _, _, _ in })
        guard case .imported = result else {
            Issue.record("expected success, got \(result)")
            return
        }
    }

    @Test func cancellingFromTheQuestionIsRethrownAndStoresNothing() async {
        await #expect(throws: CancellationError.self) {
            _ = try await makeTestImporter(sessionFactory: Self.factory()).import(
                source: .data(TestFixtures.validPDFBytes), displayLabel: "x",
                confirm: { _, _ in throw CancellationError() },
                persist: { _, _, _, _, _ in Issue.record("stored a cancelled import") })
        }
    }

    @Test func anyOtherThrowFromTheQuestionIsAStorageHandoffFailure() async throws {
        let result = try await makeTestImporter(sessionFactory: Self.factory()).import(
            source: .data(TestFixtures.validPDFBytes), displayLabel: "x",
            confirm: { _, _ in throw HostCrashed() },
            persist: { _, _, _, _, _ in Issue.record("stored after a failed question") })
        #expect(result == .rejected(kind: .storageHandoffFailed))
    }

    @Test func aTaskCancelledWhileTheUserThinksStoresNothing() async {
        let task = Task {
            try await makeTestImporter(sessionFactory: Self.factory()).import(
                source: .data(TestFixtures.validPDFBytes), displayLabel: "x",
                confirm: { _, _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                    return "x"
                },
                persist: { _, _, _, _, _ in Issue.record("stored a cancelled import") })
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test(arguments: [false, true])
    func theTimeOverTheQuestionIsNoPartOfTheDuration(persistFails: Bool) async throws {
        let asked = Asked()
        let telemetry = DurationTelemetry()
        _ = try await makeTestImporter(
            config: PDFImportConfig(telemetryGuard: telemetry),
            sessionFactory: Self.factory(), now: { asked.clock }
        ).import(
            source: .data(TestFixtures.validPDFBytes), displayLabel: "x",
            confirm: { _, _ in
                asked.advance(60_000)
                return "x"
            },
            persist: { _, _, _, _, _ in
                asked.advance(7)
                if persistFails { throw HostCrashed() }
            })
        #expect(telemetry.durations == [7])
    }
}

private final class RenderCountingBinder: PDFRendererBinder, @unchecked Sendable {
    private let lock = NSLock()
    private var _renders: [String] = []
    private let page = RenderResult.ok(
        pixels: Data(repeating: 0, count: 6 * 8 * 4), widthPx: 6, heightPx: 8, pageAspect: 0.75)

    var renders: [String] { syncLocked(lock) { _renders } }
    func probe(pdf: Data) async -> ProbeResult { .ok(pageCount: 2) }
    func render(
        pdf: Data, page: Int, widthPx: Int, heightPx: Int, sourceRect: RenderSourceRect
    ) async -> RenderResult {
        syncLocked(lock) { _renders.append("render") }
        return self.page
    }
    func renderFitted(pdf: Data, page: Int, maxPixels: Int64) async -> RenderResult {
        syncLocked(lock) { _renders.append("fitted:\(page)") }
        return self.page
    }
}

/// Three pages of different sizes, with a failure or a cancellation at a chosen point.
final class PagedBinder: PDFRendererBinder, @unchecked Sendable {
    enum Cancel: CaseIterable { case thumbnail, firstPage, lastPage, afterThePass }

    private static let sizes = [(40, 60), (60, 40), (50, 50)]
    private let failingPage: Int?
    private let cancels: Cancel?
    private let lock = NSLock()
    private var _pagesRendered: [Int] = []

    init(failingPage: Int? = nil, cancels: Cancel? = nil) {
        self.failingPage = failingPage
        self.cancels = cancels
    }

    var pagesRendered: [Int] { syncLocked(lock) { _pagesRendered } }

    func probe(pdf: Data) async -> ProbeResult { .ok(pageCount: Self.sizes.count) }

    func render(
        pdf: Data, page: Int, widthPx: Int, heightPx: Int, sourceRect: RenderSourceRect
    ) async -> RenderResult {
        cancel(if: .thumbnail)
        return Self.raster(page)
    }

    func renderFitted(pdf: Data, page: Int, maxPixels: Int64) async -> RenderResult {
        syncLocked(lock) { _pagesRendered.append(page) }
        if page == 0 { cancel(if: .firstPage) }
        if page == Self.sizes.count - 1 { cancel(if: .lastPage) }
        return page == failingPage ? .rejected(kind: .rendererFailed) : Self.raster(page)
    }

    func renderAllFitted(
        pdf: Data, pageCount: Int, maxPixels: Int64, onPage: @Sendable (Int, RenderResult) -> Bool
    ) async {
        for page in 0..<pageCount {
            let result = await renderFitted(pdf: pdf, page: page, maxPixels: maxPixels)
            if !onPage(page, result) { return }
        }
        cancel(if: .afterThePass)
    }

    private func cancel(if point: Cancel) {
        if cancels == point { withUnsafeCurrentTask { $0?.cancel() } }
    }

    private static func raster(_ page: Int) -> RenderResult {
        let (width, height) = sizes[page]
        return .ok(
            pixels: Data(repeating: 0xFF, count: width * height * 4), widthPx: width,
            heightPx: height, pageAspect: Float(width) / Float(height))
    }
}
