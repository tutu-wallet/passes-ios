import PassesPDFCore
import SwiftUI

/// A lane of documents, not a list of a host's own (`docs/adr/passes-ui-6.md`). It renders nothing
/// when `documents` is empty.
///
/// The "Documents" header is followed at once by `DocumentTrustCaption`, so the user sees it before
/// any tile. There is no flag to omit the caption.
///
/// Mirror of Android's `DocumentsLane`.
public struct DocumentsLane: View {
    public let documents: [PDFDocument]
    public let thumbnails: [PDFDocumentId: Image]
    public let onDocumentTap: (PDFDocument) -> Void

    public init(
        documents: [PDFDocument],
        thumbnails: [PDFDocumentId: Image],
        onDocumentTap: @escaping (PDFDocument) -> Void
    ) {
        self.documents = documents
        self.thumbnails = thumbnails
        self.onDocumentTap = onDocumentTap
    }

    @Environment(\.documentSemantics) private var semantics

    public var body: some View {
        if documents.isEmpty {
            EmptyView()
        } else {
            content
        }
    }

    @ViewBuilder
    private var content: some View {
        let style = semantics ?? .placeholder
        VStack(alignment: .leading, spacing: 8) {
            Text(Self.laneHeaderText)
                .font(.title3)
                .foregroundColor(style.tileForeground.swiftUIColor)
                .padding(.horizontal, 16)
            DocumentTrustCaption()
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(documents, id: \.id) { doc in
                        DocumentTile(
                            doc: doc,
                            thumbnail: thumbnails[doc.id],
                            onTap: { onDocumentTap(doc) }
                        )
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.laneBackground.swiftUIColor)
    }

    /// Mirror of Android's `LANE_HEADER_TEXT` constant. Exposed `internal`
    /// so tests can assert the displayed header matches.
    static let laneHeaderText: String = "Documents"
}
