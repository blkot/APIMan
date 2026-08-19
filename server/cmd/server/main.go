// Command server runs the APIMan storage backend: a "dumb vault" that
// stores only encrypted key material (ciphertext) and metadata, never
// plaintext API keys. All encryption happens client-side (E2E).
package main

import (
	"context"
	"errors"
	"io"
	"log"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/wangshenhao/apiman/server/internal/api"
	"github.com/wangshenhao/apiman/server/internal/store"
)

func main() {
	addr := envOr("ADDR", ":8080")
	dbPath := envOr("DB_PATH", "apiman.db")
	token := os.Getenv("API_TOKEN")
	if token == "" {
		log.Fatal("API_TOKEN environment variable is required")
	}

	// Log to stdout (docker logs) and to a file on the persistent volume so
	// it survives restarts. LOG_PATH="" disables the file.
	logPath := envOr("LOG_PATH", "/data/apiman.log")
	var logOut io.Writer = os.Stdout
	if logPath != "" {
		f, err := os.OpenFile(logPath, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o644)
		if err != nil {
			log.Fatalf("open log file %s: %v", logPath, err)
		}
		defer f.Close()
		logOut = io.MultiWriter(os.Stdout, f)
	}
	log.SetOutput(logOut)
	log.SetFlags(log.LstdFlags | log.LUTC)

	st, err := store.Open(dbPath)
	if err != nil {
		log.Fatalf("open store: %v", err)
	}
	defer st.Close()

	srv := &http.Server{
		Addr:              addr,
		Handler:           api.NewRouter(st, token),
		ReadHeaderTimeout: 5 * time.Second,
	}

	go func() {
		log.Printf("apiman server listening on %s (db: %s)", addr, dbPath)
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Fatalf("listen: %v", err)
		}
	}()

	// Graceful shutdown on Ctrl-C / SIGTERM (Docker stop).
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	<-ctx.Done()
	shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := srv.Shutdown(shutdownCtx); err != nil {
		log.Printf("shutdown: %v", err)
	}
	log.Println("apiman server stopped")
}

func envOr(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}
