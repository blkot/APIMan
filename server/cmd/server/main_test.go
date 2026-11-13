package main

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestHTTPSRedirect(t *testing.T) {
	cases := []struct {
		name     string
		https    string
		host     string
		uri      string
		location string
	}{
		{"with port", ":8443", "192.168.1.10:8080", "/api/health?x=1", "https://192.168.1.10:8443/api/health?x=1"},
		{"without port", ":8443", "nas.local", "/", "https://nas.local:8443/"},
		{"default 443", "127.0.0.1", "nas.local:8080", "/keys", "https://nas.local:443/keys"},
		{"ipv6", "[::]:8443", "[fd00::1]:8080", "/", "https://[fd00::1]:8443/"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			req := httptest.NewRequest(http.MethodGet, tc.uri, nil)
			req.Host = tc.host
			rec := httptest.NewRecorder()
			httpsRedirect(tc.https).ServeHTTP(rec, req)
			if rec.Code != http.StatusPermanentRedirect {
				t.Fatalf("status: got %d, want %d", rec.Code, http.StatusPermanentRedirect)
			}
			if got := rec.Header().Get("Location"); got != tc.location {
				t.Fatalf("location: got %q, want %q", got, tc.location)
			}
		})
	}
}
