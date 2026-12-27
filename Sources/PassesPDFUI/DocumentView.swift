import PassesImage
import PassesPDFCore
import PassesUICore
import SwiftUI

/// A `Document` inline at 1x: a PDF takes `pages`, an image arm `imageSource` (the stored display raster,
/// never the original) and `imageDecoder`; a missing one traps. No provenance is drawn: see `SECURITY.md`.
public struct DocumentView: View {
    public let doc: any Document
    public let pages: (any DocumentPageSource)?
    public let imageSource: ImageDecodeSource?
    public let imageDecoder: (any BoundedImageDecoder)?
    public let telemetry: DocumentTelemetryGuard
    public let onOpenFullScreen: (() -> Void)?
    /// Colours the frame only, never the content; pass an opaque colour.
    public let faceTint: ArgbColor?

    public init(
        doc: any Document,
        pages: (any DocumentPageSource)? = nil,
        imageSource: ImageDecodeSource? = nil,
        imageDecoder: (any BoundedImageDecoder)? = nil,
        telemetry: DocumentTelemetryGuard = DocumentTelemetryGuardNoOp.shared,
        onOpenFullScreen: (() -> Void)? = nil,
        faceTint: ArgbColor? = nil
    ) {
        self.doc = doc
        self.pages = pages
        self.imageSource = imageSource
        self.imageDecoder = imageDecoder
        self.telemetry = telemetry
        self.onOpenFullScreen = onOpenFullScreen
        self.faceTint = faceTint
    }

    public var body: some View {
        switch doc {
        case let pdf as PDFDocument:
            PdfDocumentView(
                doc: pdf,
                pages: requiredBackend(pages, "DocumentView(PDFDocument) requires a non-nil pages"),
                telemetry: telemetry,
                onOpenFullScreen: onOpenFullScreen,
                faceTint: faceTint
            )
        // wpass-8lu: a composite renders its IMAGE half through the same
        // bounded image surface as a plain image (same imageSource /
        // imageDecoder pair, no new DocumentView parameter). The barcode half
        // is consumer-composed with PassesUI.
        case is ImageDocument, is BarcodedImageDocument:
            ImageDocumentView(
                documentId: doc.documentId,
                source: requiredBackend(
                    imageSource, "DocumentView(\(type(of: doc))) requires a non-nil imageSource"),
                decoder: requiredBackend(
                    imageDecoder, "DocumentView(\(type(of: doc))) requires a non-nil imageDecoder"),
                telemetry: telemetry,
                onOpenFullScreen: onOpenFullScreen,
                faceTint: faceTint
            )
        default:
            // `DocumentSealedSetTests` fails when `documentArms` grows; this
            // switch must then be reconciled BY HAND — the pin is test-time,
            // not compile-time (Swift has no sealed protocols).
            fatalError("DocumentView: unknown Document arm \(type(of: doc))")
        }
    }

    /// The tint to paint, or nil for the flush `frameBackground`. One decision for both arms.
    static func resolvedFace(_ faceTint: ArgbColor?) -> ArgbColor? {
        faceIsTinted(faceTint) ? faceTint : nil
    }

    /// Card radius from the 26.08.08 design's card anatomy spec. Duplicated as
    /// `cardRadius` in `PassesUI`'s `ScannableCardScreen` (the Android wpass-nbr
    /// shared-token hoist is still open there too).
    static let faceRadius: CGFloat = 20

    /// Longer-side pixel cap for inline decodes (~400 pt slot at 3x). Public so
    /// host surfaces that decode stored rasters inline share the same budget.
    public static let inlineMaxPixelSize: Int = 1200
}

/// The ONE face both arms paint their slot with, so they cannot drift on the
/// single thing `faceTint` touches (contract on `DocumentView`'s type doc).
/// Background only — never a clip or filter over the content.
@MainActor
@ViewBuilder
private func documentFace(faceTint: ArgbColor?, style: DocumentSemantics) -> some View {
    if let tint = DocumentView.resolvedFace(faceTint) {
        RoundedRectangle(cornerRadius: DocumentView.faceRadius)
            .fill(tint.swiftUIColor)
    } else {
        style.frameBackground.swiftUIColor
    }
}

/// A swipeable pager of stored rasters. It fills the bounds it is given.
private struct PdfDocumentView: View {
    let doc: PDFDocument
    let pages: any DocumentPageSource
    let telemetry: DocumentTelemetryGuard
    let onOpenFullScreen: (() -> Void)?
    let faceTint: ArgbColor?

    @State private var currentPage: Int = 0
    @State private var cache: PDFThumbnailCache = PDFThumbnailCache()

    @Environment(\.documentSemantics) private var semantics

    var body: some View {
        let style = semantics ?? .placeholder
        VStack(spacing: 8) {
            pager(style: style)
            if let onOpenFullScreen {
                FullScreenBanner(
                    label: style.fullScreenBannerLabel, style: style, action: onOpenFullScreen)
            }
        }
        .onChange(of: doc.id) { _, _ in
            cache.clear()
        }
        .onDisappear {
            cache.clear()
        }
    }

    @ViewBuilder
    private func pager(style: DocumentSemantics) -> some View {
        TabView(selection: $currentPage) {
            ForEach(0..<doc.pageCount, id: \.self) { page in
                DocumentPage(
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
        .background(documentFace(faceTint: faceTint, style: style))
        .contentShape(Rectangle())
        .onTapGesture {
            onOpenFullScreen?()
        }
    }
}

/// One fixed-fit image decoded through the bounded decoder. The accessibility label is a fixed string,
/// and only the `documentId` arrives here, so no barcode or metadata field can leak in.
private struct ImageDocumentView: View {
    let documentId: any DocumentId
    let source: ImageDecodeSource
    let decoder: any BoundedImageDecoder
    let telemetry: DocumentTelemetryGuard
    let onOpenFullScreen: (() -> Void)?
    let faceTint: ArgbColor?

    @State private var viewModel = DocumentImageViewModel()

    @Environment(\.documentSemantics) private var semantics

    var body: some View {
        let style = semantics ?? .placeholder
        VStack(spacing: 8) {
            imageSlot(style: style)
            if let onOpenFullScreen {
                FullScreenBanner(
                    label: style.fullScreenBannerLabel, style: style, action: onOpenFullScreen)
            }
        }
        // Restarts when the document changes in place, so no earlier document's pixels stay.
        .task(id: documentId.value) {
            viewModel.start(
                documentId: documentId,
                source: source,
                decoder: decoder,
                maxPixelSize: DocumentView.inlineMaxPixelSize,
                telemetry: telemetry
            )
        }
        .onDisappear {
            viewModel.stop()
        }
    }

    @ViewBuilder
    private func imageSlot(style: DocumentSemantics) -> some View {
        Group {
            switch viewModel.state {
            case .loading:
                Color.clear
            case .failed:
                // Nothing renders inline (Android parity); the slot at least
                // announces itself to VoiceOver, like the PDF arm's pages.
                // `.accessibilityElement()` makes the empty color an element —
                // a label on a non-element is silently skipped.
                Color.clear
                    .accessibilityElement()
                    .accessibilityLabel("Image couldn't be displayed")
            case .rendered(let handle, _):
                handle.image
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    // D4 forbids extracting text/metadata from the image; a
                    // fixed neutral label is the only safe VoiceOver fallback.
                    // The handle's Image is decorative, so the element is
                    // created here.
                    .accessibilityElement()
                    .accessibilityLabel("Image document")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(documentFace(faceTint: faceTint, style: style))
        .contentShape(Rectangle())
        .onTapGesture {
            onOpenFullScreen?()
        }
    }
}

/// Docked discoverability hint below the content. When the consumer provides
/// no `onOpenFullScreen` the banner is absent; when wired the content itself
/// is also a tap target (handled at the slot level in both arms).
private struct FullScreenBanner: View {
    let label: String
    let style: DocumentSemantics
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.callout)
                .foregroundColor(style.fullScreenBannerForeground.swiftUIColor)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .background(style.fullScreenBannerBackground.swiftUIColor)
        }
        .buttonStyle(.plain)
    }
}

private struct DocumentPage: View {
    let document: PDFDocument
    let pageIndex: Int
    let pages: any DocumentPageSource
    let cache: PDFThumbnailCache
    let telemetry: DocumentTelemetryGuard

    @State private var viewModel = PDFThumbnailViewModel()

    var body: some View {
        // A root that stays, as on the full-screen page.
        ZStack { content }
            .onAppear {
                viewModel.start(
                    document: document,
                    page: pageIndex,
                    source: pages,
                    context: ThumbnailRenderContext(telemetry: telemetry, cache: cache),
                    maxPixelSize: DocumentView.inlineMaxPixelSize
                )
            }
            .onDisappear { viewModel.stop() }
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.state {
        case .loading:
            // Mirror of Android: loading renders nothing in the inline
            // surface; the pager itself is the placeholder.
            Color.clear
        case .failed:
            // Visually inherited from Android (nothing renders), but since
            // render-once a failure can be permanent (missing raster), so the
            // page at least announces itself to VoiceOver.
            Color.clear
                .accessibilityElement()
                .accessibilityLabel(
                    "Page \(pageIndex + 1) of \(document.pageCount) couldn't be displayed"
                )
        case .rendered(let image, _):
            image.image
                .resizable()
                .aspectRatio(contentMode: .fit)
                .accessibilityElement()
                .accessibilityLabel("Page \(pageIndex + 1) of \(document.pageCount)")
        }
    }

}
