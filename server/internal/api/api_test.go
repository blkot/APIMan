package api

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"

	"github.com/wangshenhao/apiman/server/internal/store"
)

const testToken = "test-secret-token"

func newTestServer(t *testing.T) *httptest.Server {
	t.Helper()
	st, err := store.Open(filepath.Join(t.TempDir(), "test.db"))
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	t.Cleanup(func() { st.Close() })
	return httptest.NewServer(NewRouter(st, testToken))
}

func doReq(t *testing.T, method, url, token, body string) *http.Response {
	t.Helper()
	req, err := http.NewRequest(method, url, bytes.NewBufferString(body))
	if err != nil {
		t.Fatalf("build request: %v", err)
	}
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("do request: %v", err)
	}
	t.Cleanup(func() { resp.Body.Close() })
	return resp
}

func TestHealthAndVersion(t *testing.T) {
	ts := newTestServer(t)
	resp := doReq(t, "GET", ts.URL+"/api/health", "", "")
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("health: got %d, want 200", resp.StatusCode)
	}
	var health map[string]string
	if err := json.NewDecoder(resp.Body).Decode(&health); err != nil {
		t.Fatalf("decode health: %v", err)
	}
	if health["status"] != "ok" || health["version"] == "" {
		t.Fatalf("unexpected health payload: %+v", health)
	}

	resp = doReq(t, "GET", ts.URL+"/api/version", "", "")
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("version: got %d, want 200", resp.StatusCode)
	}
	var info map[string]string
	if err := json.NewDecoder(resp.Body).Decode(&info); err != nil {
		t.Fatalf("decode version: %v", err)
	}
	if info["component"] != "server" || info["version"] != health["version"] {
		t.Fatalf("unexpected version payload: %+v", info)
	}
}

func TestAuthRequired(t *testing.T) {
	ts := newTestServer(t)
	for _, path := range []string{"POST /api/keys", "GET /api/keys", "DELETE /api/keys/x"} {
		parts := strings.Fields(path)
		resp := doReq(t, parts[0], ts.URL+"/api/"+strings.TrimPrefix(strings.Join(parts[1:], ""), "/api/"), "", "{}")
		if resp.StatusCode != http.StatusUnauthorized {
			t.Fatalf("%s: got %d, want 401", path, resp.StatusCode)
		}
	}
}

func TestCreateListGetDelete(t *testing.T) {
	ts := newTestServer(t)

	// Reject missing platform/cipher.
	resp := doReq(t, "POST", ts.URL+"/api/keys", testToken, `{"platform":"OpenAI","cipher":""}`)
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("create empty cipher: got %d, want 400", resp.StatusCode)
	}

	// Create.
	body := `{"platform":"OpenAI","label":"prod","note":"main key","cipher":"c2lwZXItYmxvYg=="}`
	resp = doReq(t, "POST", ts.URL+"/api/keys", testToken, body)
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("create: got %d, want 201", resp.StatusCode)
	}
	var created store.Entry
	if err := json.NewDecoder(resp.Body).Decode(&created); err != nil {
		t.Fatalf("decode created: %v", err)
	}
	if created.Platform != "OpenAI" || created.Cipher == "" || created.ID == "" {
		t.Fatalf("unexpected created entry: %+v", created)
	}

	// List contains it.
	resp = doReq(t, "GET", ts.URL+"/api/keys", testToken, "")
	var list []store.Entry
	if err := json.NewDecoder(resp.Body).Decode(&list); err != nil {
		t.Fatalf("decode list: %v", err)
	}
	if len(list) != 1 || list[0].Cipher == "" {
		t.Fatalf("unexpected list: %+v", list)
	}

	// Get returns cipher.
	resp = doReq(t, "GET", ts.URL+"/api/keys/"+created.ID, testToken, "")
	var got store.Entry
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode get: %v", err)
	}
	if got.Cipher != "c2lwZXItYmxvYg==" {
		t.Fatalf("get: cipher mismatch")
	}

	// Delete.
	resp = doReq(t, "DELETE", ts.URL+"/api/keys/"+created.ID, testToken, "")
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("delete: got %d, want 204", resp.StatusCode)
	}
	resp = doReq(t, "GET", ts.URL+"/api/keys/"+created.ID, testToken, "")
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("get after delete: got %d, want 404", resp.StatusCode)
	}
}

func TestUpdate(t *testing.T) {
	ts := newTestServer(t)

	body := `{"platform":"OpenAI","cipher":"dmVyc2lvbi1vbmU="}`
	resp := doReq(t, "POST", ts.URL+"/api/keys", testToken, body)
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("create: got %d, want 201", resp.StatusCode)
	}
	var created store.Entry
	if err := json.NewDecoder(resp.Body).Decode(&created); err != nil {
		t.Fatalf("decode created: %v", err)
	}

	// PUT replaces all fields and bumps updated_at.
	update := `{"platform":"DeepSeek","label":"staging","note":"moved","cipher":"dXBkYXRlZC1jaXBoZXI="}`
	resp = doReq(t, "PUT", ts.URL+"/api/keys/"+created.ID, testToken, update)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("update: got %d, want 200", resp.StatusCode)
	}
	var updated store.Entry
	if err := json.NewDecoder(resp.Body).Decode(&updated); err != nil {
		t.Fatalf("decode updated: %v", err)
	}
	if updated.Platform != "DeepSeek" || updated.Cipher != "dXBkYXRlZC1jaXBoZXI=" {
		t.Fatalf("update: fields not replaced: %+v", updated)
	}
	if updated.ID != created.ID {
		t.Fatalf("update: id changed: %s -> %s", created.ID, updated.ID)
	}
	if updated.CreatedAt != created.CreatedAt {
		t.Fatalf("update: created_at changed")
	}
	if !updated.UpdatedAt.After(created.UpdatedAt) {
		t.Fatalf("update: updated_at not bumped")
	}

	// PUT on unknown id -> 404.
	resp = doReq(t, "PUT", ts.URL+"/api/keys/doesnotexist", testToken, update)
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("update unknown: got %d, want 404", resp.StatusCode)
	}
}

func TestCreateWithClientID(t *testing.T) {
	ts := newTestServer(t)

	body := `{"id":"imported-id-123","platform":"Anthropic","cipher":"Y2lwaGVy"}`
	resp := doReq(t, "POST", ts.URL+"/api/keys", testToken, body)
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("create with id: got %d, want 201", resp.StatusCode)
	}
	var created store.Entry
	if err := json.NewDecoder(resp.Body).Decode(&created); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if created.ID != "imported-id-123" {
		t.Fatalf("create with id: got %q, want imported-id-123", created.ID)
	}

	// Duplicate id -> 500 (PK conflict), server-generated ids always unique.
	resp = doReq(t, "POST", ts.URL+"/api/keys", testToken, body)
	if resp.StatusCode != http.StatusInternalServerError {
		t.Fatalf("duplicate id: got %d, want 500", resp.StatusCode)
	}
}

func TestVaultMeta(t *testing.T) {
	ts := newTestServer(t)
	const path = "/api/vault"

	// Auth is required.
	resp := doReq(t, "GET", ts.URL+path, "", "")
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("get without token: got %d, want 401", resp.StatusCode)
	}
	resp = doReq(t, "PUT", ts.URL+path, "", "{}")
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("put without token: got %d, want 401", resp.StatusCode)
	}

	// Not configured yet.
	resp = doReq(t, "GET", ts.URL+path, testToken, "")
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("get unconfigured: got %d, want 404", resp.StatusCode)
	}

	salt := base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{0x11}, 16))
	wrapped := base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{0x22}, 60))
	valid := func() string {
		return `{"kdf":{"algo":"PBKDF2-HMAC-SHA256","iterations":210000,"salt":"` + salt +
			`"},"wrappedKey":"` + wrapped + `"}`
	}

	invalid := []string{
		`{"kdf":{"algo":"scrypt","iterations":210000,"salt":"` + salt + `"},"wrappedKey":"` + wrapped + `"}`,
		`{"kdf":{"algo":"PBKDF2-HMAC-SHA256","iterations":99999,"salt":"` + salt + `"},"wrappedKey":"` + wrapped + `"}`,
		`{"kdf":{"algo":"PBKDF2-HMAC-SHA256","iterations":5000001,"salt":"` + salt + `"},"wrappedKey":"` + wrapped + `"}`,
		`{"kdf":{"algo":"PBKDF2-HMAC-SHA256","iterations":210000,"salt":"not base64!"},"wrappedKey":"` + wrapped + `"}`,
		`{"kdf":{"algo":"PBKDF2-HMAC-SHA256","iterations":210000,"salt":"` + salt + `"},"wrappedKey":"AAAA"}`,
		`{"kdf":{"algo":"PBKDF2-HMAC-SHA256","iterations":210000,"salt":"` + salt + `"},"wrappedKey":"not base64!"}`,
	}
	for _, body := range invalid {
		resp := doReq(t, "PUT", ts.URL+path, testToken, body)
		if resp.StatusCode != http.StatusBadRequest {
			t.Fatalf("put invalid: got %d, want 400 (body %s)", resp.StatusCode, body)
		}
	}

	// Create.
	resp = doReq(t, "PUT", ts.URL+path, testToken, valid())
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("put: got %d, want 200", resp.StatusCode)
	}
	var stored store.VaultMeta
	if err := json.NewDecoder(resp.Body).Decode(&stored); err != nil {
		t.Fatalf("decode put response: %v", err)
	}
	if stored.KDF.Algo != "PBKDF2-HMAC-SHA256" || stored.KDF.Iterations != 210000 ||
		stored.KDF.Salt != salt || stored.WrappedKey != wrapped {
		t.Fatalf("unexpected stored meta: %+v", stored)
	}
	if stored.UpdatedAt.IsZero() {
		t.Fatalf("updatedAt not set")
	}

	// Read back.
	resp = doReq(t, "GET", ts.URL+path, testToken, "")
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("get: got %d, want 200", resp.StatusCode)
	}
	var got store.VaultMeta
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode get response: %v", err)
	}
	if got.WrappedKey != wrapped || got.KDF.Salt != salt {
		t.Fatalf("get mismatch: %+v", got)
	}

	// Overwrite (e.g. user changed the sync password).
	salt2 := base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{0x33}, 16))
	wrapped2 := base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{0x44}, 60))
	body2 := `{"kdf":{"algo":"PBKDF2-HMAC-SHA256","iterations":210000,"salt":"` + salt2 +
		`"},"wrappedKey":"` + wrapped2 + `"}`
	resp = doReq(t, "PUT", ts.URL+path, testToken, body2)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("put overwrite: got %d, want 200", resp.StatusCode)
	}
	resp = doReq(t, "GET", ts.URL+path, testToken, "")
	var after store.VaultMeta
	if err := json.NewDecoder(resp.Body).Decode(&after); err != nil {
		t.Fatalf("decode after overwrite: %v", err)
	}
	if after.WrappedKey != wrapped2 || after.KDF.Salt != salt2 {
		t.Fatalf("overwrite not applied: %+v", after)
	}
}

func TestIssuerEntryKindRoundtrip(t *testing.T) {
	ts := newTestServer(t)
	body := `{"platform":"OpenCode","label":"APIMan management","cipher":"Y2lwaGVy","kind":"issuer"}`
	resp := doReq(t, "POST", ts.URL+"/api/keys", testToken, body)
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("create issuer: got %d, want 201", resp.StatusCode)
	}
	var created store.Entry
	if err := json.NewDecoder(resp.Body).Decode(&created); err != nil {
		t.Fatalf("decode issuer: %v", err)
	}
	if created.Kind != "issuer" {
		t.Fatalf("issuer kind = %q, want issuer", created.Kind)
	}

	resp = doReq(t, "GET", ts.URL+"/api/keys/"+created.ID, testToken, "")
	var got store.Entry
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatalf("decode get issuer: %v", err)
	}
	if got.Kind != "issuer" {
		t.Fatalf("get issuer kind = %q, want issuer", got.Kind)
	}

	resp = doReq(t, "POST", ts.URL+"/api/keys", testToken,
		`{"platform":"OpenCode","cipher":"Y2lwaGVy","kind":"unknown"}`)
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("invalid kind: got %d, want 400", resp.StatusCode)
	}
}
