package api

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"net/http"
	"strconv"
	"strings"

	"github.com/wangshenhao/apiman/server/internal/store"
)

type createClientRequest struct {
	Name   string   `json:"name"`
	Scopes []string `json:"scopes"`
}

type createClientResponse struct {
	Client store.APIClient `json:"client"`
	Token  string          `json:"token"`
}

// handleCreateClient is intentionally admin-only. It returns the plaintext
// token exactly once; the server persists only its SHA-256 hash.
func handleCreateClient(st *store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var req createClientRequest
		if err := decodeJSON(w, r, &req); err != nil {
			writeError(w, http.StatusBadRequest, "invalid JSON body")
			return
		}
		req.Name = strings.TrimSpace(req.Name)
		if req.Name == "" {
			writeError(w, http.StatusBadRequest, "name is required")
			return
		}
		if len(req.Scopes) == 0 {
			writeError(w, http.StatusBadRequest, "at least one scope is required")
			return
		}
		seen := map[string]bool{}
		for _, scope := range req.Scopes {
			if !isKnownScope(scope) {
				writeError(w, http.StatusBadRequest, "unknown scope: "+scope)
				return
			}
			if seen[scope] {
				writeError(w, http.StatusBadRequest, "duplicate scope: "+scope)
				return
			}
			seen[scope] = true
		}

		raw := make([]byte, 32)
		if _, err := rand.Read(raw); err != nil {
			writeError(w, http.StatusInternalServerError, "failed to generate token")
			return
		}
		token := "apiman_" + base64.RawURLEncoding.EncodeToString(raw)
		sum := sha256.Sum256([]byte(token))
		client := store.APIClient{
			ID:     newID(),
			Name:   req.Name,
			Scopes: req.Scopes,
		}
		if err := st.CreateAPIClient(r.Context(), &client, hex.EncodeToString(sum[:])); err != nil {
			writeError(w, http.StatusInternalServerError, "failed to create client")
			return
		}
		writeJSON(w, http.StatusCreated, createClientResponse{Client: client, Token: token})
	}
}

func handleListClients(st *store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		clients, err := st.ListAPIClients(r.Context())
		if err != nil {
			writeError(w, http.StatusInternalServerError, "failed to list clients")
			return
		}
		if clients == nil {
			clients = []store.APIClient{}
		}
		writeJSON(w, http.StatusOK, clients)
	}
}

func handleRevokeClient(st *store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if err := st.RevokeAPIClient(r.Context(), r.PathValue("id")); err != nil {
			writeError(w, http.StatusNotFound, "not found")
			return
		}
		w.WriteHeader(http.StatusNoContent)
	}
}

func handleListAudit(st *store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		limit := 200
		if raw := r.URL.Query().Get("limit"); raw != "" {
			if parsed, err := strconv.Atoi(raw); err == nil && parsed > 0 && parsed <= 1000 {
				limit = parsed
			}
		}
		events, err := st.ListAuditLogs(r.Context(), limit)
		if err != nil {
			writeError(w, http.StatusInternalServerError, "failed to read audit log")
			return
		}
		if events == nil {
			events = []store.AuditLog{}
		}
		writeJSON(w, http.StatusOK, events)
	}
}
