package store

import (
	"context"
	"database/sql"
	"errors"
	"strings"
	"time"

	_ "modernc.org/sqlite" // pure-Go SQLite driver, no CGO (easy Docker cross-build)
)

// Entry is a single stored API key. Cipher holds the client-side encrypted
// blob (base64). The server never sees or touches plaintext keys.
type Entry struct {
	ID       string `json:"id"`
	Platform string `json:"platform"`
	Label    string `json:"label"`
	Note     string `json:"note"`
	Cipher   string `json:"cipher"`
	// Kind distinguishes normal inference credentials from non-releasable
	// provider management/issuer credentials. Existing rows default to secret.
	Kind      string    `json:"kind"`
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

// APIClient is a scoped, revocable token issued to a client or device. The
// plaintext token is returned only once when it is created; only its SHA-256
// hash is persisted.
type APIClient struct {
	ID         string     `json:"id"`
	Name       string     `json:"name"`
	Scopes     []string   `json:"scopes"`
	CreatedAt  time.Time  `json:"createdAt"`
	LastUsedAt *time.Time `json:"lastUsedAt,omitempty"`
	RevokedAt  *time.Time `json:"revokedAt,omitempty"`
}

// AuditLog is one authenticated API operation. It deliberately contains no
// request bodies because they may contain encrypted key material.
type AuditLog struct {
	ID        int64     `json:"id"`
	Principal string    `json:"principal"`
	Action    string    `json:"action"`
	Method    string    `json:"method"`
	Path      string    `json:"path"`
	Status    int       `json:"status"`
	Remote    string    `json:"remote"`
	CreatedAt time.Time `json:"createdAt"`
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
    kind       TEXT NOT NULL DEFAULT 'secret',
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
CREATE TABLE IF NOT EXISTS api_clients (
    id           TEXT PRIMARY KEY,
    name         TEXT NOT NULL,
    token_hash   TEXT NOT NULL UNIQUE,
    scopes       TEXT NOT NULL,
    created_at   TEXT NOT NULL,
    last_used_at TEXT,
    revoked_at   TEXT
);
CREATE INDEX IF NOT EXISTS idx_api_clients_token_hash ON api_clients(token_hash);
CREATE TABLE IF NOT EXISTS audit_log (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    principal  TEXT NOT NULL,
    action     TEXT NOT NULL,
    method     TEXT NOT NULL,
    path       TEXT NOT NULL,
    status     INTEGER NOT NULL,
    remote     TEXT NOT NULL,
    created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_audit_log_created_at ON audit_log(created_at);
`
	if _, err := db.Exec(schema); err != nil {
		db.Close()
		return nil, err
	}
	if err := ensureColumn(db, "keys", "kind",
		`ALTER TABLE keys ADD COLUMN kind TEXT NOT NULL DEFAULT 'secret'`); err != nil {
		db.Close()
		return nil, err
	}
	return &Store{db: db}, nil
}

func ensureColumn(db *sql.DB, table, column, alter string) error {
	rows, err := db.Query(`PRAGMA table_info(` + table + `)`)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var cid int
		var name, kind string
		var notNull, pk int
		var defaultValue any
		if err := rows.Scan(&cid, &name, &kind, &notNull, &defaultValue, &pk); err != nil {
			return err
		}
		if name == column {
			return nil
		}
	}
	if err := rows.Err(); err != nil {
		return err
	}
	_, err = db.Exec(alter)
	return err
}

// Close releases the underlying database.
func (s *Store) Close() error { return s.db.Close() }

// Create inserts a new entry, filling in CreatedAt/UpdatedAt in place.
func (s *Store) Create(ctx context.Context, e *Entry) error {
	now := time.Now().UTC()
	e.CreatedAt, e.UpdatedAt = now, now
	if e.Kind == "" {
		e.Kind = "secret"
	}
	_, err := s.db.ExecContext(ctx,
		`INSERT INTO keys (id, platform, label, note, cipher, kind, created_at, updated_at)
		 VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
		e.ID, e.Platform, e.Label, e.Note, e.Cipher, e.Kind,
		timeFmt(e.CreatedAt), timeFmt(e.UpdatedAt),
	)
	return err
}

// List returns all entries (cipher included — it is already encrypted, and
// the client needs it to show/decrypt keys in the menu bar with one request).
func (s *Store) List(ctx context.Context) ([]Entry, error) {
	rows, err := s.db.QueryContext(ctx,
		`SELECT id, platform, label, note, cipher, kind, created_at, updated_at
		 FROM keys ORDER BY platform, created_at`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var out []Entry
	for rows.Next() {
		var e Entry
		var ca, ua string
		if err := rows.Scan(&e.ID, &e.Platform, &e.Label, &e.Note, &e.Cipher, &e.Kind, &ca, &ua); err != nil {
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
		`SELECT id, platform, label, note, cipher, kind, created_at, updated_at
		 FROM keys WHERE id = ?`, id).
		Scan(&e.ID, &e.Platform, &e.Label, &e.Note, &e.Cipher, &e.Kind, &ca, &ua)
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
	if e.Kind == "" {
		e.Kind = "secret"
	}
	_, err := s.db.ExecContext(ctx,
		`UPDATE keys SET platform=?, label=?, note=?, cipher=?, kind=?, updated_at=? WHERE id=?`,
		e.Platform, e.Label, e.Note, e.Cipher, e.Kind, timeFmt(now), id)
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

// CreateAPIClient stores a hashed client token and scopes.
func (s *Store) CreateAPIClient(ctx context.Context, c *APIClient, tokenHash string) error {
	now := time.Now().UTC()
	c.CreatedAt = now
	_, err := s.db.ExecContext(ctx,
		`INSERT INTO api_clients (id, name, token_hash, scopes, created_at)
 VALUES (?, ?, ?, ?, ?)`,
		c.ID, c.Name, tokenHash, strings.Join(c.Scopes, ","), timeFmt(now))
	return err
}

// ListAPIClients returns all client token metadata without token hashes.
func (s *Store) ListAPIClients(ctx context.Context) ([]APIClient, error) {
	rows, err := s.db.QueryContext(ctx,
		`SELECT id, name, scopes, created_at, last_used_at, revoked_at
 FROM api_clients ORDER BY created_at DESC`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []APIClient
	for rows.Next() {
		var c APIClient
		var scopes, created string
		var lastUsed, revoked sql.NullString
		if err := rows.Scan(&c.ID, &c.Name, &scopes, &created, &lastUsed, &revoked); err != nil {
			return nil, err
		}
		c.Scopes = splitScopes(scopes)
		c.CreatedAt, _ = time.Parse(time.RFC3339Nano, created)
		if lastUsed.Valid {
			t, _ := time.Parse(time.RFC3339Nano, lastUsed.String)
			c.LastUsedAt = &t
		}
		if revoked.Valid {
			t, _ := time.Parse(time.RFC3339Nano, revoked.String)
			c.RevokedAt = &t
		}
		out = append(out, c)
	}
	return out, rows.Err()
}

// ClientByTokenHash looks up a non-revoked client by the SHA-256 hash of its
// bearer token. It also refreshes last_used_at.
func (s *Store) ClientByTokenHash(ctx context.Context, tokenHash string) (*APIClient, error) {
	var c APIClient
	var scopes, created string
	var lastUsed, revoked sql.NullString
	err := s.db.QueryRowContext(ctx,
		`SELECT id, name, scopes, created_at, last_used_at, revoked_at
 FROM api_clients WHERE token_hash = ?`, tokenHash).
		Scan(&c.ID, &c.Name, &scopes, &created, &lastUsed, &revoked)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNotFound
	}
	if err != nil {
		return nil, err
	}
	if revoked.Valid {
		return nil, ErrNotFound
	}
	c.Scopes = splitScopes(scopes)
	c.CreatedAt, _ = time.Parse(time.RFC3339Nano, created)
	now := time.Now().UTC()
	if _, err := s.db.ExecContext(ctx,
		`UPDATE api_clients SET last_used_at = ? WHERE id = ?`,
		timeFmt(now), c.ID); err != nil {
		return nil, err
	}
	c.LastUsedAt = &now
	return &c, nil
}

// RevokeAPIClient marks a client token as revoked.
func (s *Store) RevokeAPIClient(ctx context.Context, id string) error {
	res, err := s.db.ExecContext(ctx,
		`UPDATE api_clients SET revoked_at = ? WHERE id = ? AND revoked_at IS NULL`,
		timeFmt(time.Now().UTC()), id)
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

// AddAuditLog appends an audit record.
func (s *Store) AddAuditLog(ctx context.Context, a *AuditLog) error {
	now := time.Now().UTC()
	a.CreatedAt = now
	res, err := s.db.ExecContext(ctx,
		`INSERT INTO audit_log (principal, action, method, path, status, remote, created_at)
 VALUES (?, ?, ?, ?, ?, ?, ?)`,
		a.Principal, a.Action, a.Method, a.Path, a.Status, a.Remote, timeFmt(now))
	if err != nil {
		return err
	}
	a.ID, _ = res.LastInsertId()
	return nil
}

// ListAuditLogs returns newest audit entries first.
func (s *Store) ListAuditLogs(ctx context.Context, limit int) ([]AuditLog, error) {
	if limit <= 0 || limit > 1000 {
		limit = 200
	}
	rows, err := s.db.QueryContext(ctx,
		`SELECT id, principal, action, method, path, status, remote, created_at
 FROM audit_log ORDER BY id DESC LIMIT ?`, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []AuditLog
	for rows.Next() {
		var a AuditLog
		var created string
		if err := rows.Scan(&a.ID, &a.Principal, &a.Action, &a.Method, &a.Path,
			&a.Status, &a.Remote, &created); err != nil {
			return nil, err
		}
		a.CreatedAt, _ = time.Parse(time.RFC3339Nano, created)
		out = append(out, a)
	}
	return out, rows.Err()
}

func splitScopes(raw string) []string {
	if raw == "" {
		return nil
	}
	parts := strings.Split(raw, ",")
	out := make([]string, 0, len(parts))
	for _, part := range parts {
		if part = strings.TrimSpace(part); part != "" {
			out = append(out, part)
		}
	}
	return out
}
