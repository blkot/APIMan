// Package api exposes the HTTP API for the APIMan vault.
package api

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"strings"
	"time"

	"github.com/wangshenhao/apiman/server/internal/store"
	"github.com/wangshenhao/apiman/server/internal/version"
	"github.com/wangshenhao/apiman/server/web"
)

const maxBodyBytes = 1 << 20 // 1 MiB is plenty for a key + metadata

const (
	vaultKDFAlgo       = "PBKDF2-HMAC-SHA256"
	vaultMinIterations = 100_000
	vaultMaxIterations = 5_000_000
	vaultMinSaltBytes  = 8
	vaultMaxSaltBytes  = 64
	vaultMinWrapBytes  = 12 + 16 + 32 // nonce + tag + 256-bit vault key
	vaultMaxWrapBytes  = 4096
)

// NewRouter builds the HTTP mux with hybrid authentication:
//   - the legacy API_TOKEN remains an all-powerful administrator token;
//   - per-client tokens stored as hashes in SQLite carry explicit scopes.
//
// The server is a dumb vault: it stores whatever ciphertext the client sends
// and never decrypts it. It does not know the master password, so leaked DB
// files are worthless without the client's key material.
func NewRouter(st *store.Store, token string) http.Handler {
	mux := http.NewServeMux()
	auth := newAuthenticator(st, token)

	mux.HandleFunc("GET /api/health", handleHealth)
	mux.HandleFunc("GET /api/version", handleVersion)
	mux.HandleFunc("POST /api/keys", auth.require(ScopeKeysWrite, handleCreate(st)))
	mux.HandleFunc("GET /api/keys", auth.require(ScopeKeysRead, handleList(st)))
	mux.HandleFunc("GET /api/keys/{id}", auth.require(ScopeKeysRead, handleGet(st)))
	mux.HandleFunc("PUT /api/keys/{id}", auth.require(ScopeKeysWrite, handleUpdate(st)))
	mux.HandleFunc("DELETE /api/keys/{id}", auth.require(ScopeKeysDelete, handleDelete(st)))
	mux.HandleFunc("GET /api/vault", auth.require(ScopeVaultRead, handleGetVault(st)))
	mux.HandleFunc("PUT /api/vault", auth.require(ScopeVaultWrite, handlePutVault(st)))
	mux.HandleFunc("POST /api/clients", auth.require(ScopeClients, handleCreateClient(st)))
	mux.HandleFunc("GET /api/clients", auth.require(ScopeClients, handleListClients(st)))
	mux.HandleFunc("DELETE /api/clients/{id}", auth.require(ScopeClients, handleRevokeClient(st)))
	mux.HandleFunc("GET /api/audit", auth.require(ScopeClients, handleListAudit(st)))

	// Browser client (static assets, no server-side secrets).
	mux.Handle("GET /", web.Handler())

	return observeRequests(st, mux)
}

func observeRequests(st *store.Store, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		rec := &statusRecorder{ResponseWriter: w, status: http.StatusOK}
		meta := &requestMeta{}
		ctx := context.WithValue(r.Context(), requestMetaKey{}, meta)
		start := time.Now()
		next.ServeHTTP(rec, r.WithContext(ctx))
		elapsed := time.Since(start).Round(time.Millisecond)
		log.Printf("%s %s %s -> %d (%s)",
			r.RemoteAddr, r.Method, r.URL.Path, rec.status, elapsed)

		if strings.HasPrefix(r.URL.Path, "/api/") &&
			r.URL.Path != "/api/health" && r.URL.Path != "/api/version" {
			principalName := meta.PrincipalName
			if principalName == "" {
				principalName = "anonymous"
			}
			_ = st.AddAuditLog(context.Background(), &store.AuditLog{
				Principal: principalName,
				Action:    r.Method + " " + r.URL.Path,
				Method:    r.Method,
				Path:      r.URL.Path,
				Status:    rec.status,
				Remote:    r.RemoteAddr,
			})
		}
	})
}

// statusRecorder captures the response status code for request logging.
type statusRecorder struct {
	http.ResponseWriter
	status int
}

func (r *statusRecorder) WriteHeader(code int) {
	r.status = code
	r.ResponseWriter.WriteHeader(code)
}

func handleHealth(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, map[string]string{
		"status":  "ok",
		"version": version.Version,
	})
}

func handleVersion(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, map[string]string{
		"component": version.Component,
		"version":   version.Version,
	})
}

type createRequest struct {
	ID       string `json:"id,omitempty"` // optional client-chosen id (backup import)
	Platform string `json:"platform"`
	Label    string `json:"label"`
	Note     string `json:"note"`
	Cipher   string `json:"cipher"`
	Kind     string `json:"kind,omitempty"`
}

func normalizeKind(raw string) (string, error) {
	switch kind := strings.TrimSpace(raw); kind {
	case "", "secret":
		return "secret", nil
	case "issuer":
		return "issuer", nil
	default:
		return "", errors.New("invalid kind")
	}
}

func handleCreate(st *store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var req createRequest
		if err := decodeJSON(w, r, &req); err != nil {
			writeError(w, http.StatusBadRequest, "invalid JSON body")
			return
		}
		if strings.TrimSpace(req.Platform) == "" {
			writeError(w, http.StatusBadRequest, "platform is required")
			return
		}
		if strings.TrimSpace(req.Cipher) == "" {
			writeError(w, http.StatusBadRequest, "cipher is required")
			return
		}
		kind, err := normalizeKind(req.Kind)
		if err != nil {
			writeError(w, http.StatusBadRequest, "invalid kind")
			return
		}

		id := req.ID
		if id == "" {
			id = newID()
		}
		e := store.Entry{
			ID:       id,
			Platform: strings.TrimSpace(req.Platform),
			Label:    req.Label,
			Note:     req.Note,
			Cipher:   req.Cipher,
			Kind:     kind,
		}
		if err := st.Create(r.Context(), &e); err != nil {
			writeError(w, http.StatusInternalServerError, "failed to store entry")
			log.Printf("create: %v", err)
			return
		}
		writeJSON(w, http.StatusCreated, e)
	}
}

func handleList(st *store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		entries, err := st.List(r.Context())
		if err != nil {
			writeError(w, http.StatusInternalServerError, "failed to list entries")
			log.Printf("list: %v", err)
			return
		}
		if entries == nil {
			entries = []store.Entry{}
		}
		writeJSON(w, http.StatusOK, entries)
	}
}

func handleGet(st *store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		e, err := st.Get(r.Context(), r.PathValue("id"))
		if errors.Is(err, store.ErrNotFound) {
			writeError(w, http.StatusNotFound, "not found")
			return
		}
		if err != nil {
			writeError(w, http.StatusInternalServerError, "failed to get entry")
			log.Printf("get: %v", err)
			return
		}
		writeJSON(w, http.StatusOK, e)
	}
}

func handleUpdate(st *store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var req createRequest
		if err := decodeJSON(w, r, &req); err != nil {
			writeError(w, http.StatusBadRequest, "invalid JSON body")
			return
		}
		if strings.TrimSpace(req.Platform) == "" {
			writeError(w, http.StatusBadRequest, "platform is required")
			return
		}
		if strings.TrimSpace(req.Cipher) == "" {
			writeError(w, http.StatusBadRequest, "cipher is required")
			return
		}
		kind, err := normalizeKind(req.Kind)
		if err != nil {
			writeError(w, http.StatusBadRequest, "invalid kind")
			return
		}

		e := store.Entry{
			Platform: strings.TrimSpace(req.Platform),
			Label:    req.Label,
			Note:     req.Note,
			Cipher:   req.Cipher,
			Kind:     kind,
		}
		updated, err := st.Update(r.Context(), r.PathValue("id"), &e)
		if errors.Is(err, store.ErrNotFound) {
			writeError(w, http.StatusNotFound, "not found")
			return
		}
		if err != nil {
			writeError(w, http.StatusInternalServerError, "failed to update entry")
			log.Printf("update: %v", err)
			return
		}
		writeJSON(w, http.StatusOK, updated)
	}
}

type vaultMetaRequest struct {
	KDF struct {
		Algo       string `json:"algo"`
		Iterations int    `json:"iterations"`
		Salt       string `json:"salt"`
	} `json:"kdf"`
	WrappedKey string `json:"wrappedKey"`
}

func handleGetVault(st *store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		m, err := st.GetVaultMeta(r.Context())
		if errors.Is(err, store.ErrNotFound) {
			writeError(w, http.StatusNotFound, "vault sync is not configured")
			return
		}
		if err != nil {
			writeError(w, http.StatusInternalServerError, "failed to read vault metadata")
			log.Printf("get vault meta: %v", err)
			return
		}
		writeJSON(w, http.StatusOK, m)
	}
}

func handlePutVault(st *store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var req vaultMetaRequest
		if err := decodeJSON(w, r, &req); err != nil {
			writeError(w, http.StatusBadRequest, "invalid JSON body")
			return
		}
		if req.KDF.Algo != vaultKDFAlgo {
			writeError(w, http.StatusBadRequest, "unsupported KDF algorithm")
			return
		}
		if req.KDF.Iterations < vaultMinIterations || req.KDF.Iterations > vaultMaxIterations {
			writeError(w, http.StatusBadRequest, "invalid KDF iterations")
			return
		}
		salt, err := base64.StdEncoding.DecodeString(req.KDF.Salt)
		if err != nil || len(salt) < vaultMinSaltBytes || len(salt) > vaultMaxSaltBytes {
			writeError(w, http.StatusBadRequest, "invalid KDF salt")
			return
		}
		wrapped, err := base64.StdEncoding.DecodeString(req.WrappedKey)
		if err != nil || len(wrapped) < vaultMinWrapBytes || len(wrapped) > vaultMaxWrapBytes {
			writeError(w, http.StatusBadRequest, "invalid wrapped key")
			return
		}

		m := &store.VaultMeta{
			KDF: store.VaultKDF{
				Algo:       req.KDF.Algo,
				Iterations: req.KDF.Iterations,
				Salt:       req.KDF.Salt,
			},
			WrappedKey: req.WrappedKey,
		}
		stored, err := st.PutVaultMeta(r.Context(), m)
		if err != nil {
			writeError(w, http.StatusInternalServerError, "failed to store vault metadata")
			log.Printf("put vault meta: %v", err)
			return
		}
		writeJSON(w, http.StatusOK, stored)
	}
}

func handleDelete(st *store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if err := st.Delete(r.Context(), r.PathValue("id")); err != nil {
			if errors.Is(err, store.ErrNotFound) {
				writeError(w, http.StatusNotFound, "not found")
				return
			}
			writeError(w, http.StatusInternalServerError, "failed to delete entry")
			log.Printf("delete: %v", err)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	}
}

// newID returns a URL-safe random 16-byte hex id (crypto/rand, no uuid dep).
func newID() string {
	b := make([]byte, 16)
	if _, err := rand.Read(b); err != nil {
		panic("crypto/rand failure: " + err.Error())
	}
	return hex.EncodeToString(b)
}

func decodeJSON(w http.ResponseWriter, r *http.Request, v any) error {
	r.Body = http.MaxBytesReader(w, r.Body, maxBodyBytes)
	dec := json.NewDecoder(r.Body)
	dec.DisallowUnknownFields()
	return dec.Decode(v)
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	if err := json.NewEncoder(w).Encode(v); err != nil {
		log.Printf("encode response: %v", err)
	}
}

func writeError(w http.ResponseWriter, status int, msg string) {
	writeJSON(w, status, map[string]string{"error": msg})
}
