import Foundation

/// The on-disk schema: names, version, DDL and migrations, which only go forward.
/// A build older than the file refuses to open it (`StorageError.unsupported`).
public enum Schema {
    public static let databaseName: String = "walt_passes.db"

    public static let version: Int = 11

    public enum Tables {
        public static let schemaMeta: String = "schema_meta"
        public static let passes: String = "passes"
        public static let passImages: String = "pass_images"
        public static let passLocales: String = "pass_locales"
        public static let passArchives: String = "pass_archives"
        public static let passLocalizedImages: String = "pass_localized_images"
        public static let documents: String = "documents"
        public static let documentThumbnails: String = "document_thumbnails"
        public static let documentListThumbnails: String = "document_list_thumbnails"
        public static let documentPageRasters: String = "document_page_rasters"
        public static let scannableCards: String = "scannable_cards"
        public static let freePageWipe: String = "wipe_free_pages"
    }

    public enum MetaKeys {
        public static let schemaVersion: String = "schema_version"
        public static let wrappedDbKey: String = "wrapped_db_key"
        public static let wrappedDbKeyIv: String = "wrapped_db_key_iv"
        public static let keyAlias: String = "key_alias"
        public static let keyBacking: String = "key_backing"
        public static let freePagesWiped: String = "free_pages_wiped"
        public static let freePagesWipeDraining: String = "free_pages_wipe_draining"
    }

    /// Statements that introduced the v3 scannable-cards table. Kept verbatim so a
    /// v2 -> v3 upgrade still produces the historical shape; the v3 -> v4 migration
    /// then rewrites the table. Fresh installs skip this and go straight to
    /// `v4ScannableCardTables`.
    private static let v3ScannableCardTables: [String] = [
        """
        CREATE TABLE IF NOT EXISTS scannable_cards (
            id                  INTEGER PRIMARY KEY AUTOINCREMENT,
            payload             TEXT    NOT NULL,
            format              TEXT    NOT NULL,
            label               TEXT    NOT NULL,
            color_argb          INTEGER,
            created_at_epoch_ms INTEGER NOT NULL
        )
        """,
        "CREATE INDEX IF NOT EXISTS idx_scannable_cards_created_at " + "ON scannable_cards(created_at_epoch_ms)",
    ]

    /// Statements that introduce the v4 scannable-cards table — the v3 shape minus the
    /// `color_argb` column. Used by `ddl` for fresh installs at v4 and beyond. Existing
    /// v3 installs reach the same shape via the `v3ToV4DropColorColumn` table-rewrite
    /// migration.
    private static let v4ScannableCardTables: [String] = [
        """
        CREATE TABLE IF NOT EXISTS scannable_cards (
            id                  INTEGER PRIMARY KEY AUTOINCREMENT,
            payload             TEXT    NOT NULL,
            format              TEXT    NOT NULL,
            label               TEXT    NOT NULL,
            created_at_epoch_ms INTEGER NOT NULL
        )
        """,
        "CREATE INDEX IF NOT EXISTS idx_scannable_cards_created_at " + "ON scannable_cards(created_at_epoch_ms)",
    ]

    /// v3 -> v4 migration. Drops the `color_argb` column from the scannable_cards table.
    /// Implemented as a table-rewrite (RENAME / CREATE / INSERT...SELECT / DROP) rather
    /// than `ALTER TABLE DROP COLUMN` so the migration works on every SQLCipher version
    /// the project ships on without depending on SQLite 3.35+ semantics. Row identity is
    /// preserved by re-using each row's explicit `id` in the INSERT; SQLite's
    /// AUTOINCREMENT bookkeeping in `sqlite_sequence` updates to max(id) on insert, so
    /// subsequent inserts do not collide with surviving rows.
    private static let v3ToV4DropColorColumn: [String] = [
        "ALTER TABLE scannable_cards RENAME TO scannable_cards_v3",
        """
        CREATE TABLE scannable_cards (
            id                  INTEGER PRIMARY KEY AUTOINCREMENT,
            payload             TEXT    NOT NULL,
            format              TEXT    NOT NULL,
            label               TEXT    NOT NULL,
            created_at_epoch_ms INTEGER NOT NULL
        )
        """,
        // Explicit column list intentional — SELECT * would pull color_argb and shift
        // column order on the target table.
        """
        INSERT INTO scannable_cards (id, payload, format, label, created_at_epoch_ms)
            SELECT id, payload, format, label, created_at_epoch_ms FROM scannable_cards_v3
        """,
        "DROP TABLE scannable_cards_v3",
        "CREATE INDEX IF NOT EXISTS idx_scannable_cards_created_at " + "ON scannable_cards(created_at_epoch_ms)",
    ]

    /// Statements that introduce the v2 document tables. Referenced from both `ddl` (for
    /// fresh installs) and `migrations[1]` (for v1 -> v2 upgrades) so the two paths
    /// cannot drift.
    static let v2DocumentTables: [String] = [
        """
        CREATE TABLE IF NOT EXISTS documents (
            id                  INTEGER PRIMARY KEY AUTOINCREMENT,
            display_label       TEXT    NOT NULL,
            pdf_bytes           BLOB    NOT NULL,
            byte_count          INTEGER NOT NULL,
            page_count          INTEGER NOT NULL,
            imported_at_epoch_ms INTEGER NOT NULL
        )
        """,
        "CREATE INDEX IF NOT EXISTS idx_documents_imported_at ON documents(imported_at_epoch_ms)",
        """
        CREATE TABLE IF NOT EXISTS document_thumbnails (
            document_id INTEGER NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
            bytes       BLOB    NOT NULL,
            PRIMARY KEY (document_id)
        )
        """,
    ]

    /// Statements that introduce the v6 page-raster table (ios-dts.16 render-once).
    /// Referenced from both `ddl` (fresh installs) and `migrations[5]` (v5 -> v6 upgrades)
    /// so the two paths cannot drift. iOS-ONLY: Android renders pages per-open inside its
    /// isolated `:pdfRenderer` sandbox and stores no rasters; iOS has no sandbox, so pages
    /// are rendered once at import and display consumes these Walt-produced blobs.
    /// iOS v7/v8 mirror Android v6/v7, landed with ios-dts.1.
    private static let v6PageRasterTables: [String] = [
        """
        CREATE TABLE IF NOT EXISTS document_page_rasters (
            document_id INTEGER NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
            page_index  INTEGER NOT NULL,
            bytes       BLOB    NOT NULL,
            width_px    INTEGER NOT NULL,
            height_px   INTEGER NOT NULL,
            PRIMARY KEY (document_id, page_index)
        )
        """
    ]

    /// v6 -> v7 migration (mirror of Android's V5_TO_V6_ADD_DOCUMENT_FORMAT). Adds the
    /// `format` container discriminator plus the decoded image dimensions (wpass-i9x).
    /// Pure additive ALTERs; every existing row is a PDF, which is exactly what the
    /// DEFAULT backfills. `pdf_bytes` is reused verbatim for image bytes — renaming
    /// would force a table rewrite for no audit gain; `loadDocumentBytes` is already
    /// kind-agnostic.
    private static let v7DocumentFormatColumns: [String] = [
        "ALTER TABLE documents ADD COLUMN format TEXT NOT NULL DEFAULT 'pdf'",
        "ALTER TABLE documents ADD COLUMN width_px INTEGER",
        "ALTER TABLE documents ADD COLUMN height_px INTEGER",
    ]

    /// v7 -> v8 migration (mirror of Android's V6_TO_V7_ADD_BARCODE, wpass-8lu). Adds
    /// the composite-artifact columns: a barcode extracted from an imported image,
    /// carried on the same `documents` row so the composite stays ONE artifact / ONE
    /// row. Both nullable: NULL for every existing row and for any image with no
    /// detected barcode. A row is a composite iff BOTH are non-null; `format` stays the
    /// image container, so a composite reads back as an image row that additionally
    /// carries a barcode. Pure additive ALTERs; no row can fail.
    private static let v8BarcodeColumns: [String] = [
        "ALTER TABLE documents ADD COLUMN barcode_payload TEXT",
        "ALTER TABLE documents ADD COLUMN barcode_format TEXT",
    ]

    /// v9: the original `.pkpass` bytes. A sidecar, not a column, so no query on `passes` can load
    /// them; passes stored earlier have no row.
    private static let v9PassArchiveTable: [String] = [
        """
        CREATE TABLE IF NOT EXISTS pass_archives (
            pass_id INTEGER NOT NULL REFERENCES passes(id) ON DELETE CASCADE,
            bytes   BLOB    NOT NULL,
            PRIMARY KEY (pass_id)
        )
        """
    ]

    /// v10: a pass's images under `<locale>.lproj/`. A table of its own, since `pass_images` is keyed by role
    /// alone; passes stored earlier have no rows.
    private static let v10PassLocalizedImageTable: [String] = [
        """
        CREATE TABLE IF NOT EXISTS pass_localized_images (
            pass_id    INTEGER NOT NULL REFERENCES passes(id) ON DELETE CASCADE,
            locale_tag TEXT    NOT NULL,
            role       TEXT    NOT NULL,
            bytes      BLOB    NOT NULL,
            PRIMARY KEY (pass_id, locale_tag, role)
        )
        """
    ]

    /// v11: a document's picture for a list, where its thumbnail is larger than the list box, and the index
    /// its lookup reads `documents` through. Documents stored earlier have no row.
    private static let v11DocumentListThumbnailTable: [String] = [
        """
        CREATE TABLE IF NOT EXISTS document_list_thumbnails (
            document_id INTEGER NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
            bytes       BLOB    NOT NULL,
            PRIMARY KEY (document_id)
        )
        """,
        "CREATE INDEX IF NOT EXISTS idx_documents_list_shape ON documents(id, format, width_px, height_px)",
    ]

    /// The DDL block that brings a fresh database to `version`. Statements are listed in
    /// dependency order (parent tables before child tables); they are executed in a
    /// single transaction by the implementation.
    ///
    /// The `documents` table is created in its historical v2 shape and brought to
    /// current by appending the v7/v8 ALTERs, exactly as the migration chain does —
    /// baking new columns into the CREATE instead would diverge the fresh-install
    /// `sqlite_master` from the migrated one and break the
    /// `freshInstallAndFullMigrationChainLandAtTheSameSchema` parity guard. Every
    /// future column on an existing table must follow the same append-an-ALTER rule.
    /// Consequence: `ddl` is no longer idempotent (ADD COLUMN has no IF NOT EXISTS): a
    /// populated file whose version row is absent OR unreadable now refuses to open
    /// (duplicate column name) where the old idempotent DDL silently re-stamped it —
    /// fail-closed, at the cost of no self-heal for that tampering-or-bug-only state.
    public static let ddl: [String] = {
        // One typed list: chained with `+`, these take the compiler seconds to type-check.
        let steps: [[String]] = [
            passTables, v2DocumentTables, v4ScannableCardTables, v6PageRasterTables, v7DocumentFormatColumns,
            v8BarcodeColumns, v9PassArchiveTable, v10PassLocalizedImageTable, v11DocumentListThumbnailTable,
        ]
        return steps.flatMap { $0 }
    }()

    private static let passTables: [String] = [
        """
        CREATE TABLE IF NOT EXISTS schema_meta (
            key   TEXT PRIMARY KEY NOT NULL,
            value BLOB NOT NULL
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS passes (
            id                    INTEGER PRIMARY KEY AUTOINCREMENT,
            type                  TEXT    NOT NULL,
            serial_number         TEXT    NOT NULL,
            organization_name     TEXT    NOT NULL,
            description           TEXT    NOT NULL,
            expiration_epoch_ms   INTEGER,
            voided                INTEGER NOT NULL DEFAULT 0,
            signature_status_kind TEXT    NOT NULL,
            pass_json             BLOB    NOT NULL,
            created_at_epoch_ms   INTEGER NOT NULL,
            updated_at_epoch_ms   INTEGER NOT NULL,
            user_label            TEXT
        )
        """,
        "CREATE INDEX IF NOT EXISTS idx_passes_type ON passes(type)",
        "CREATE INDEX IF NOT EXISTS idx_passes_expiration ON passes(expiration_epoch_ms)",
        """
        CREATE UNIQUE INDEX IF NOT EXISTS idx_passes_identity
            ON passes(type, serial_number, organization_name)
        """,
        """
        CREATE TABLE IF NOT EXISTS pass_images (
            pass_id INTEGER NOT NULL REFERENCES passes(id) ON DELETE CASCADE,
            role    TEXT    NOT NULL,
            bytes   BLOB    NOT NULL,
            PRIMARY KEY (pass_id, role)
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS pass_locales (
            pass_id      INTEGER NOT NULL REFERENCES passes(id) ON DELETE CASCADE,
            locale_tag   TEXT    NOT NULL,
            strings_json BLOB    NOT NULL,
            PRIMARY KEY (pass_id, locale_tag)
        )
        """,
    ]

    /// v4 -> v5 migration. Adds the nullable `user_label` column to `passes` for the
    /// user-supplied display-label override. Additive (existing rows get NULL); mirrored in
    /// `ddl` so fresh installs and upgrades reach the same shape.
    private static let v4ToV5AddUserLabel: [String] = [
        "ALTER TABLE passes ADD COLUMN user_label TEXT"
    ]

    /// Forward-only migrations keyed by `fromVersion`, each run in one transaction with its version bump.
    /// The iOS numbers run ahead of Android's: v6 (page rasters) and v11 (list thumbnails) are iOS-only.
    public static let migrations: [Int: [String]] = [
        1: v2DocumentTables,
        2: v3ScannableCardTables,
        3: v3ToV4DropColorColumn,
        4: v4ToV5AddUserLabel,
        5: v6PageRasterTables,
        6: v7DocumentFormatColumns,
        7: v8BarcodeColumns,
        8: v9PassArchiveTable,
        9: v10PassLocalizedImageTable,
        10: v11DocumentListThumbnailTable,
    ]
}
