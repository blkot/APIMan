package api

import (
	"encoding/json"
	"net/http"
	"testing"
)

type createClientTestResponse struct {
	Client struct {
		ID     string   `json:"id"`
		Name   string   `json:"name"`
		Scopes []string `json:"scopes"`
	} `json:"client"`
	Token string `json:"token"`
}

func TestScopedClientTokens(t *testing.T) {
	ts := newTestServer(t)

	// Admin token can issue a read-only client token.
	resp := doReq(t, "POST", ts.URL+"/api/clients", testToken,
		`{"name":"read-only agent","scopes":["keys.read"]}`)
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("create client: got %d, want 201", resp.StatusCode)
	}
	var created createClientTestResponse
	if err := json.NewDecoder(resp.Body).Decode(&created); err != nil {
		t.Fatalf("decode client: %v", err)
	}
	if created.Token == "" || created.Client.ID == "" {
		t.Fatalf("missing token/client id: %+v", created)
	}

	// Read is allowed.
	resp = doReq(t, "GET", ts.URL+"/api/keys", created.Token, "")
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("client read: got %d, want 200", resp.StatusCode)
	}

	// Write is forbidden without the write scope.
	resp = doReq(t, "POST", ts.URL+"/api/keys", created.Token,
		`{"platform":"OpenAI","cipher":"Y2lwaGVy"}`)
	if resp.StatusCode != http.StatusForbidden {
		t.Fatalf("client write without scope: got %d, want 403", resp.StatusCode)
	}

	// Admin-only endpoints are forbidden for this client.
	resp = doReq(t, "GET", ts.URL+"/api/clients", created.Token, "")
	if resp.StatusCode != http.StatusForbidden {
		t.Fatalf("client list with read scope: got %d, want 403", resp.StatusCode)
	}

	// Revocation takes effect immediately.
	resp = doReq(t, "DELETE", ts.URL+"/api/clients/"+created.Client.ID, testToken, "")
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("revoke client: got %d, want 204", resp.StatusCode)
	}
	resp = doReq(t, "GET", ts.URL+"/api/keys", created.Token, "")
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("revoked client: got %d, want 401", resp.StatusCode)
	}

	// Admin audit log records the client's read and the rejected write.
	resp = doReq(t, "GET", ts.URL+"/api/audit?limit=20", testToken, "")
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("audit: got %d, want 200", resp.StatusCode)
	}
	var events []struct {
		Principal string `json:"principal"`
		Status    int    `json:"status"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&events); err != nil {
		t.Fatalf("decode audit: %v", err)
	}
	seenForbidden := false
	seenReadOK := false
	for _, event := range events {
		if event.Principal == "read-only agent" && event.Status == http.StatusForbidden {
			seenForbidden = true
		}
		if event.Principal == "read-only agent" && event.Status == http.StatusOK {
			seenReadOK = true
		}
	}
	if !seenForbidden || !seenReadOK {
		t.Fatalf("audit did not include scoped client events: %+v", events)
	}
}

func TestCreateClientRejectsUnknownScope(t *testing.T) {
	ts := newTestServer(t)
	resp := doReq(t, "POST", ts.URL+"/api/clients", testToken,
		`{"name":"bad","scopes":["keys.read","root.everything"]}`)
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("unknown scope: got %d, want 400", resp.StatusCode)
	}
}
