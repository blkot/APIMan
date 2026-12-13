package web

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func get(t *testing.T, path string) *httptest.ResponseRecorder {
	t.Helper()
	rec := httptest.NewRecorder()
	Handler().ServeHTTP(rec, httptest.NewRequest(http.MethodGet, path, nil))
	return rec
}

func TestIndexServed(t *testing.T) {
	rec := get(t, "/")
	if rec.Code != http.StatusOK {
		t.Fatalf("GET /: got %d, want 200", rec.Code)
	}
	body := rec.Body.String()
	if !strings.Contains(body, "APIMan") {
		t.Fatalf("GET /: body does not look like the app")
	}
	if !strings.Contains(body, "app.js") {
		t.Fatalf("GET /: missing app.js reference")
	}
	if rec.Header().Get("Content-Security-Policy") == "" {
		t.Fatalf("GET /: missing Content-Security-Policy header")
	}
	if rec.Header().Get("X-Content-Type-Options") != "nosniff" {
		t.Fatalf("GET /: missing nosniff header")
	}
}

func TestAssetsServed(t *testing.T) {
	for _, path := range []string{"/app.js", "/styles.css"} {
		rec := get(t, path)
		if rec.Code != http.StatusOK {
			t.Fatalf("GET %s: got %d, want 200", path, rec.Code)
		}
		if rec.Body.Len() == 0 {
			t.Fatalf("GET %s: empty body", path)
		}
	}
}

func TestProviderIconServed(t *testing.T) {
	rec := get(t, "/icons/openai.png")
	if rec.Code != http.StatusOK {
		t.Fatalf("GET /icons/openai.png: got %d, want 200", rec.Code)
	}
	if rec.Body.Len() == 0 {
		t.Fatalf("GET /icons/openai.png: empty body")
	}
	if got := rec.Header().Get("Content-Type"); !strings.HasPrefix(got, "image/png") {
		t.Fatalf("GET /icons/openai.png: content-type %q, want image/png", got)
	}
}

func TestVersionDisplays(t *testing.T) {
	index := get(t, "/").Body.String()
	if !strings.Contains(index, `id="auth-version"`) || !strings.Contains(index, `id="version-info"`) {
		t.Fatalf("index is missing version display elements")
	}
	js := get(t, "/app.js").Body.String()
	if !strings.Contains(js, "WEB_VERSION") || !strings.Contains(js, "loadServerVersion") {
		t.Fatalf("app.js is missing web/server version display logic")
	}
}
