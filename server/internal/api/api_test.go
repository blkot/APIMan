package api

import (
	"bytes"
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

func TestHealth(t *testing.T) {
	ts := newTestServer(t)
	resp := doReq(t, "GET", ts.URL+"/api/health", "", "")
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("health: got %d, want 200", resp.StatusCode)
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
