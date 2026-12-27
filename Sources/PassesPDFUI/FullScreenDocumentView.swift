import PassesImage
import PassesPDFCore
import SwiftUI

/// A `Document` full screen, with pinch-zoom, pan and a close control; backends are as on `DocumentView`.
/// No provenance is drawn: `SECURITY.md` says where this surface may be entered from.
public struct FullScreenDocumentView: View {
    public let doc: any Document
    public let pages: (any DocumentPageSource)?
    public let imageSource: ImageDecodeSource?
    public let imageDecoder: (any BoundedImageDecoder)?
    public let onClose: () -> Void
    public let telemetry: DocumentTelemetryGuard
    /// Zero-based PDF page to open on, clamped; read once. Image arms ignore it.
    public let initialPage: Int
    let closeButton: ((@escaping () -> Void) -> AnyView)?

    /// `closeButton` lets the host swap the close chrome (mirror of Android's
    /// `closeButton` slot, wlt-d3d); it receives the close handler and MUST wire
    /// it — the slot changes chrome only, never whether the surface can close.
    /// nil keeps the kernel default.
    public init(
        doc: any Document,
        pages: (any DocumentPageSource)? = nil,
        imageSource: ImageDecodeSource? = nil,
        imageDecoder: (any BoundedImageDecoder)? = nil,
        onClose: @escaping () -> Void,
        telemetry: DocumentTelemetryGuard = DocumentTelemetryGuardNoOp.shared,
        initialPage: Int = 0,
        closeButton: ((@escaping () -> Void) -> AnyView)? = nil
    ) {
        self.doc = doc
        self.pages = pages
        self.imageSource = imageSource
        self.imageDecoder = imageDecoder
        self.onClose = onClose
        self.telemetry = telemetry
        self.initialPage = initialPage
        self.closeButton = closeButton
    }

    /// Longer-side cap for full-screen decodes, shared by the pager's stored-
    /// raster inflate and the image arm's bounded decode. A 2048-square
    /// request box: the decoder aspect-fits inside it and never upscales, so
    /// output lands at or under the 4 MP ceiling — Android's aspect-shaped
    /// slot × maxScale clamp is a NEAR, not exact, equivalent, and there is
    /// no sub-rect path (the bounded decoder has none, deliberately). It is
    /// also the decode's own ceiling: stored raster dimensions are
    /// caller-declared integers the storage layer never verifies against the
    /// blob (the uniform-budget rule).
    static let fullScreenMaxPixelSize: Int = 2048

    @Environment(\.documentSemantics) private var semantics

    public var body: some View {
        let style = semantics ?? .placeholder
        ZStack(alignment: .topLeading) {
            arm(style: style)
            if let closeButton {
                closeButton(onClose)
            } else {
                CloseFullScreenButton(
                    label: style.closeFullScreenLabel, style: style, action: onClose
                )
                .padding(12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(style.frameBackground.swiftUIColor)
    }

    @ViewBuilder
    private func arm(style: DocumentSemantics) -> some View {
        switch doc {
        case let pdf as PDFDocument:
            FullScreenPdfView(
                doc: pdf,
                pages: requiredBackend(
                    pages, "FullScreenDocumentView(PDFDocument) requires a non-nil pages"),
                telemetry: telemetry,
                initialPage: initialPage
            )
        case is ImageDocument, is BarcodedImageDocument:
            FullScreenImageView(
                documentId: doc.documentId,
                source: requiredBackend(
                    imageSource,
                    "FullScreenDocumentView(\(type(of: doc))) requires a non-nil imageSource"),
                decoder: requiredBackend(
                    imageDecoder,
                    "FullScreenDocumentView(\(type(of: doc))) requires a non-nil imageDecoder"),
                telemetry: telemetry
            )
        default:
            // `DocumentSealedSetTests` fails when `documentArms` grows; this
            // switch must then be reconciled BY HAND (test-time pin, as on
            // `DocumentView`).
            fatalError("FullScreenDocumentView: unknown Document arm \(type(of: doc))")
        }
    }
}

/// The PDF arm: swipeable pager of zoomable stored-raster pages (render-once).
/// Internal, not private, so the seeded selection is testable.
struct FullScreenPdfView: View {
    let doc: PDFDocument
    let pages: any DocumentPageSource
    let telemetry: DocumentTelemetryGuard

    @State private(set) var currentPage: Int
    @State private var cache: PDFThumbnailCache = PDFThumbnailCache()

    init(
        doc: PDFDocument, pages: any DocumentPageSource, telemetry: DocumentTelemetryGuard,
        initialPage: Int
    ) {
        self.doc = doc
        self.pages = pages
        self.telemetry = telemetry
        _currentPage = State(
            initialValue: Self.clampedInitialPage(initialPage, pageCount: doc.pageCount))
    }

    /// Android's `coerceIn(0, max(pageCount - 1, 0))`: a document with no
    /// pages clamps to 0 instead of trapping on an empty range.
    static func clampedInitialPage(_ page: Int, pageCount: Int) -> Int {
        min(max(page, 0), max(pageCount, 1) - 1)
    }

    var body: some View {
        TabView(selection: $currentPage) {
            ForEach(0..<doc.pageCount, id: \.self) { page in
                FullScreenPage(
                    document: doc,
                    pageIndex: page,
                    pages: pages,
                    cache: cache,
                    telemetry: telemetry
                )
                .tag(page)
            }
        }
        #if os(iOS)
        .tabViewStyle(.page(indexDisplayMode: .never))
        #endif
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: doc.id) { _, _ in
            cache.clear()
        }
        .onDisappear {
            cache.clear()
        }
    }
}

/// The image arm: a single zoomable image — no pager, no cache (an image is
/// one page). Serves the composite identically: only the `DocumentId`
/// supertype arrives here, so no barcode field can leak in.
private struct FullScreenImageView: View {
    let documentId: any DocumentId
    let source: ImageDecodeSource
    let decoder: any BoundedImageDecoder
    let telemetry: DocumentTelemetryGuard

    @State private var viewModel = DocumentImageViewModel()

    var body: some View {
        content
            .task(id: documentId.value) {
                viewModel.start(
                    documentId: documentId,
                    source: source,
                    decoder: decoder,
                    maxPixelSize: FullScreenDocumentView.fullScreenMaxPixelSize,
                    telemetry: telemetry
                )
            }
            .onDisappear {
                viewModel.stop()
            }
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.state {
        case .loading:
            Color.clear
        case .failed:
            Color.clear
                .accessibilityElement()
                .accessibilityLabel("Image couldn't be displayed")
        case .rendered(let handle, _):
            ZoomableContent(label: Text("Image document")) {
                handle.image
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

private struct CloseFullScreenButton: View {
    let label: String
    let style: DocumentSemantics
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.callout)
                .foregroundColor(style.fullScreenBannerForeground.swiftUIColor)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(style.fullScreenBannerBackground.swiftUIColor)
        }
        .buttonStyle(.plain)
    }
}

private struct FullScreenPage: View {
    let document: PDFDocument
    let pageIndex: Int
    let pages: any DocumentPageSource
    let cache: PDFThumbnailCache
    let telemetry: DocumentTelemetryGuard

    @State private var viewModel = PDFThumbnailViewModel()

    var body: some View {
        // A root that stays: a page that swaps its root view while loading stops the pager mid-swipe.
        ZStack { content }
            .onAppear {
                viewModel.start(
                    document: document,
                    page: pageIndex,
                    source: pages,
                    context: ThumbnailRenderContext(telemetry: telemetry, cache: cache),
                    maxPixelSize: FullScreenDocumentView.fullScreenMaxPixelSize
                )
            }
            .onDisappear { viewModel.stop() }
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.state {
        case .loading:
            Color.clear
        case .failed:
            // Nothing renders (Android mirror), but a render-once failure can
            // be permanent, so the page announces itself to VoiceOver.
            Color.clear
                .accessibilityElement()
                .accessibilityLabel(
                    "Page \(pageIndex + 1) of \(document.pageCount) couldn't be displayed"
                )
        case .rendered(let image, _):
            ZoomableContent(label: Text("Page \(pageIndex + 1) of \(document.pageCount)")) {
                image.image
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
