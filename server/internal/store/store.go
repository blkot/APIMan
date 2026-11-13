package store

import (
	"context"
	"database/sql"
	"errors"
	"time"

	_ "modernc.org/sqlite" // pure-Go SQLite driver, no CGO (easy Docker cross-build)
)

// Entry is a single stored API key. Cipher holds the client-side encrypted
// blob (base64). The server never sees or touches plaintext keys.
type Entry struct {
	ID        string    `json:"id"`
	Platform  string    `json:"platform"`
	Label     string    `json:"label"`
	Note      string    `json:"note"`
	Cipher    string    `json:"cipher"`
	CreatedAt time.Time `json:"createdAt"`
	UpdatedAt time.Time `json:"updatedAt"`
}

var errNotFound = errors.New("entry not found")

// ErrNotFound is returned for unknown IDs (or missing vault metadata).
var ErrNotFound = errNotFound

// VaultKDF describes how the cross-platform sync envelope was derived.
type VaultKDF struct {
	Algo       string `json:"algo"`
	Iterations int    `json:"iterations"`
	Salt       string `json:"salt"` // base64
}

// VaultMeta is the server-stored, client-encrypted sync envelope: a vault
// key wrapped with a key derived from the user's master password. The server
// cannot decrypt it.
type VaultMeta struct {
	KDF        VaultKDF  `json:"kdf"`
	WrappedKey string    `json:"wrappedKey"` // base64(nonce||ciphertext||tag)
	UpdatedAt  time.Time `json:"updatedAt"`
}

// Store wraps a SQLite database.
type Store struct {
	db *sql.DB
}

// Open opens (creating if needed) the SQLite database at path.
func Open(path string) (*Store, error) {
	db, err := sql.Open("sqlite", path)
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1) // SQLite: single writer

	if _, err := db.Exec(`PRAGMA journal_mode=WAL;`); err != nil {
		db.Close()
		return nil, err
	}
	if _, err := db.Exec(`PRAGMA foreign_keys=ON;`); err != nil {
		db.Close()
		return nil, err
	}

	const schema = `
CREATE TABLE IF NOT EXISTS keys (
    id         TEXT PRIMARY KEY,
    platform   TEXT NOT NULL,
    label      TEXT NOT NULL DEFAULT '',
    note       TEXT NOT NULL DEFAULT '',
    cipher     TEXT NOT NULL,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_keys_platform ON keys(platform);
CREATE TABLE IF NOT EXISTS vault_meta (
    id             INTEGER PRIMARY KEY CHECK (id = 1),
    kdf_algo       TEXT NOT NULL,
    kdf_iterations INTEGER NOT NULL,
    kdf_salt       TEXT NOT NULL,
    wrapped_key    TEXT NOT NULL,
    updated_at     TEXT NOT NULL
);
`
	if _, err := db.Exec(schema); err != nil {
		db.Close()
		return nil, err
	}
	return &Store{db: db}, nil
}

// Close releases the underlying database.
func (s *Store) Close() error { return s.db.Close() }

// Create inserts a new entry, filling in CreatedAt/UpdatedAt in place.
func (s *Store) Create(ctx context.Context, e *Entry) error {
	now := time.Now().UTC()
	e.CreatedAt, e.UpdatedAt = now, now
	_, err := s.db.ExecContext(ctx,
		`INSERT INTO keys (id, platform, label, note, cipher, created_at, updated_at)
		 VALUES (?, ?, ?, ?, ?, ?, ?)`,
		e.ID, e.Platform, e.Label, e.Note, e.Cipher,
		timeFmt(e.CreatedAt), timeFmt(e.UpdatedAt),
	)
	return err
}

// List returns all entries (cipher included — it is already encrypted, and
// the client needs it to show/decrypt keys in the menu bar with one request).
func (s *Store) List(ctx context.Context) ([]Entry, error) {
	rows, err := s.db.QueryContext(ctx,
		`SELECT id, platform, label, note, cipher, created_at, updated_at
		 FROM keys ORDER BY platform, created_at`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var out []Entry
	for rows.Next() {
		var e Entry
		var ca, ua string
		if err := rows.Scan(&e.ID, &e.Platform, &e.Label, &e.Note, &e.Cipher, &ca, &ua); err != nil {
			return nil, err
		}
		e.CreatedAt, _ = time.Parse(time.RFC3339Nano, ca)
		e.UpdatedAt, _ = time.Parse(time.RFC3339Nano, ua)
		out = append(out, e)
	}
	return out, rows.Err()
}

// Get returns a single entry by ID.
func (s *Store) Get(ctx context.Context, id string) (*Entry, error) {
	var e Entry
	var ca, ua string
	err := s.db.QueryRowContext(ctx,
		`SELECT id, platform, label, note, cipher, created_at, updated_at
		 FROM keys WHERE id = ?`, id).
		Scan(&e.ID, &e.Platform, &e.Label, &e.Note, &e.Cipher, &ca, &ua)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, err
	}
	e.CreatedAt, _ = time.Parse(time.RFC3339Nano, ca)
	e.UpdatedAt, _ = time.Parse(time.RFC3339Nano, ua)
	return &e, nil
}

// Update replaces an entry's fields (full PUT semantics), bumping UpdatedAt.
// Returns the stored entry, or ErrNotFound if id is unknown.
func (s *Store) Update(ctx context.Context, id string, e *Entry) (*Entry, error) {
	if _, err := s.Get(ctx, id); err != nil {
		return nil, err
	}
	now := time.Now().UTC()
	e.UpdatedAt = now
	_, err := s.db.ExecContext(ctx,
		`UPDATE keys SET platform=?, label=?, note=?, cipher=?, updated_at=? WHERE id=?`,
		e.Platform, e.Label, e.Note, e.Cipher, timeFmt(now), id)
	if err != nil {
		return nil, err
	}
	return s.Get(ctx, id)
}

// Delete removes an entry by ID. Returns ErrNotFound if absent.
func (s *Store) Delete(ctx context.Context, id string) error {
	res, err := s.db.ExecContext(ctx, `DELETE FROM keys WHERE id = ?`, id)
	if err != nil {
		return err
	}
	n, err := res.RowsAffected()
	if err != nil {
		return err
	}
	if n == 0 {
		return ErrNotFound
	}
	return nil
}

// GetVaultMeta returns the stored sync envelope, or ErrNotFound when the
// user has not enabled cross-platform sync yet.
func (s *Store) GetVaultMeta(ctx context.Context) (*VaultMeta, error) {
	var m VaultMeta
	var updated string
	err := s.db.QueryRowContext(ctx,
		`SELECT kdf_algo, kdf_iterations, kdf_salt, wrapped_key, updated_at
		 FROM vault_meta WHERE id = 1`).
		Scan(&m.KDF.Algo, &m.KDF.Iterations, &m.KDF.Salt, &m.WrappedKey, &updated)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, err
	}
	m.UpdatedAt, _ = time.Parse(time.RFC3339Nano, updated)
	return &m, nil
}

// PutVaultMeta inserts or replaces the single sync envelope and returns the
// stored record with a fresh UpdatedAt.
func (s *Store) PutVaultMeta(ctx context.Context, m *VaultMeta) (*VaultMeta, error) {
	now := time.Now().UTC()
	m.UpdatedAt = now
	_, err := s.db.ExecContext(ctx,
		`INSERT INTO vault_meta (id, kdf_algo, kdf_iterations, kdf_salt, wrapped_key, updated_at)
		 VALUES (1, ?, ?, ?, ?, ?)
		 ON CONFLICT(id) DO UPDATE SET
		     kdf_algo = excluded.kdf_algo,
		     kdf_iterations = excluded.kdf_iterations,
		     kdf_salt = excluded.kdf_salt,
		     wrapped_key = excluded.wrapped_key,
		     updated_at = excluded.updated_at`,
		m.KDF.Algo, m.KDF.Iterations, m.KDF.Salt, m.WrappedKey, timeFmt(now))
	if err != nil {
		return nil, err
	}
	return s.GetVaultMeta(ctx)
}

const rfc3339nano = "2006-01-02T15:04:05.999999999Z07:00"

func timeFmt(t time.Time) string { return t.UTC().Format(time.RFC3339Nano) }
