CREATE TABLE IF NOT EXISTS schema_meta (
    key   TEXT PRIMARY KEY NOT NULL,
    value BLOB NOT NULL
);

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
);

CREATE INDEX IF NOT EXISTS idx_passes_type ON passes(type);

CREATE INDEX IF NOT EXISTS idx_passes_expiration ON passes(expiration_epoch_ms);

CREATE UNIQUE INDEX IF NOT EXISTS idx_passes_identity
    ON passes(type, serial_number, organization_name);

CREATE TABLE IF NOT EXISTS pass_images (
    pass_id INTEGER NOT NULL REFERENCES passes(id) ON DELETE CASCADE,
    role    TEXT    NOT NULL,
    bytes   BLOB    NOT NULL,
    PRIMARY KEY (pass_id, role)
);

CREATE TABLE IF NOT EXISTS pass_locales (
    pass_id      INTEGER NOT NULL REFERENCES passes(id) ON DELETE CASCADE,
    locale_tag   TEXT    NOT NULL,
    strings_json BLOB    NOT NULL,
    PRIMARY KEY (pass_id, locale_tag)
);

CREATE TABLE IF NOT EXISTS documents (
    id                  INTEGER PRIMARY KEY AUTOINCREMENT,
    display_label       TEXT    NOT NULL,
    pdf_bytes           BLOB    NOT NULL,
    byte_count          INTEGER NOT NULL,
    page_count          INTEGER NOT NULL,
    imported_at_epoch_ms INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_documents_imported_at ON documents(imported_at_epoch_ms);

CREATE TABLE IF NOT EXISTS document_thumbnails (
    document_id INTEGER NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
    bytes       BLOB    NOT NULL,
    PRIMARY KEY (document_id)
);

CREATE TABLE IF NOT EXISTS scannable_cards (
    id                  INTEGER PRIMARY KEY AUTOINCREMENT,
    payload             TEXT    NOT NULL,
    format              TEXT    NOT NULL,
    label               TEXT    NOT NULL,
    created_at_epoch_ms INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_scannable_cards_created_at ON scannable_cards(created_at_epoch_ms);

CREATE TABLE IF NOT EXISTS document_page_rasters (
    document_id INTEGER NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
    page_index  INTEGER NOT NULL,
    bytes       BLOB    NOT NULL,
    width_px    INTEGER NOT NULL,
    height_px   INTEGER NOT NULL,
    PRIMARY KEY (document_id, page_index)
);

ALTER TABLE documents ADD COLUMN format TEXT NOT NULL DEFAULT 'pdf';

ALTER TABLE documents ADD COLUMN width_px INTEGER;

ALTER TABLE documents ADD COLUMN height_px INTEGER;

ALTER TABLE documents ADD COLUMN barcode_payload TEXT;

ALTER TABLE documents ADD COLUMN barcode_format TEXT;

CREATE TABLE IF NOT EXISTS pass_archives (
    pass_id INTEGER NOT NULL REFERENCES passes(id) ON DELETE CASCADE,
    bytes   BLOB    NOT NULL,
    PRIMARY KEY (pass_id)
);
