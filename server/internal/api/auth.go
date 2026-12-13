package api

import (
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"net/http"
	"strings"

	"github.com/wangshenhao/apiman/server/internal/store"
)

const (
	ScopeKeysRead   = "keys.read"
	ScopeKeysWrite  = "keys.write"
	ScopeKeysDelete = "keys.delete"
	ScopeVaultRead  = "vault.read"
	ScopeVaultWrite = "vault.write"
	ScopeClients    = "clients.admin"
)

var allScopes = []string{
	ScopeKeysRead, ScopeKeysWrite, ScopeKeysDelete,
	ScopeVaultRead, ScopeVaultWrite, ScopeClients,
}

func isKnownScope(scope string) bool {
	for _, candidate := range allScopes {
		if scope == candidate {
			return true
		}
	}
	return false
}

type principal struct {
	Name  string
	Admin bool
	Scope map[string]bool
}

func (p *principal) can(scope string) bool {
	if p == nil {
		return false
	}
	return p.Admin || p.Scope[scope]
}

type requestMeta struct {
	PrincipalName string
}

type requestMetaKey struct{}

type authenticator struct {
	store      *store.Store
	adminToken string
}

func newAuthenticator(st *store.Store, adminToken string) *authenticator {
	return &authenticator{store: st, adminToken: adminToken}
}

// require resolves the Bearer token to either the legacy administrator token
// or a scoped client token, then checks the required scope.
func (a *authenticator) require(scope string, next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		token := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
		if token == "" {
			writeError(w, http.StatusUnauthorized, "unauthorized")
			return
		}

		var p *principal
		if subtle.ConstantTimeCompare([]byte(token), []byte(a.adminToken)) == 1 {
			p = &principal{Name: "admin", Admin: true, Scope: map[string]bool{}}
		} else {
			sum := sha256.Sum256([]byte(token))
			client, err := a.store.ClientByTokenHash(r.Context(), hex.EncodeToString(sum[:]))
			if err != nil {
				writeError(w, http.StatusUnauthorized, "unauthorized")
				return
			}
			allowed := make(map[string]bool, len(client.Scopes))
			for _, s := range client.Scopes {
				allowed[s] = true
			}
			p = &principal{Name: client.Name, Scope: allowed}
		}

		if meta, ok := r.Context().Value(requestMetaKey{}).(*requestMeta); ok {
			meta.PrincipalName = p.Name
		}
		if !p.can(scope) {
			writeError(w, http.StatusForbidden, "forbidden: missing scope "+scope)
			return
		}
		next(w, r.WithContext(context.WithValue(r.Context(), principalKey{}, p)))
	}
}

type principalKey struct{}

func principalFromContext(ctx context.Context) *principal {
	p, _ := ctx.Value(principalKey{}).(*principal)
	return p
}
