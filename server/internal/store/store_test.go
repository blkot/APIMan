package store

import (
	"context"
	"database/sql"
	"path/filepath"
	"testing"

	_ "modernc.org/sqlite"
)

func TestOpenMigratesKindColumnOnLegacyDatabase(t *testing.T) {
	path := filepath.Join(t.TempDir(), "legacy.db")
	db, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatalf("open legacy db: %v", err)
	}
	_, err = db.Exec(`CREATE TABLE keys (
id TEXT PRIMARY KEY,
platform TEXT NOT NULL,
label TEXT NOT NULL DEFAULT '',
note TEXT NOT NULL DEFAULT '',
cipher TEXT NOT NULL,
created_at TEXT NOT NULL,
updated_at TEXT NOT NULL
)`)
	if err != nil {
		t.Fatalf("create legacy schema: %v", err)
	}
	if err := db.Close(); err != nil {
		t.Fatalf("close legacy db: %v", err)
	}

	st, err := Open(path)
	if err != nil {
		t.Fatalf("open migrated store: %v", err)
	}
	defer st.Close()

	e := Entry{ID: "issuer-1", Platform: "OpenCode", Cipher: "cipher", Kind: "issuer"}
	if err := st.Create(context.Background(), &e); err != nil {
		t.Fatalf("create issuer entry: %v", err)
	}
	got, err := st.Get(context.Background(), e.ID)
	if err != nil {
		t.Fatalf("get issuer entry: %v", err)
	}
	if got.Kind != "issuer" {
		t.Fatalf("kind = %q, want issuer", got.Kind)
	}
}
