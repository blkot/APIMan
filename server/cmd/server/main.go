// Command server runs the APIMan storage backend: a "dumb vault" that
// stores only encrypted key material (ciphertext) and metadata, never
// plaintext API keys. All encryption happens client-side (E2E).
package main

import (
	"context"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/wangshenhao/apiman/server/internal/api"
	"github.com/wangshenhao/apiman/server/internal/store"
	"github.com/wangshenhao/apiman/server/internal/version"
)

func main() {
	addr := envOr("ADDR", ":8080")
	dbPath := envOr("DB_PATH", "apiman.db")
	token := os.Getenv("API_TOKEN")
	if token == "" {
		log.Fatal("API_TOKEN environment variable is required")
	}
	tlsCert, tlsKey := os.Getenv("TLS_CERT"), os.Getenv("TLS_KEY")
	if (tlsCert == "") != (tlsKey == "") {
		log.Fatal("TLS_CERT and TLS_KEY must be set together")
	}
	useTLS := tlsCert != "" && tlsKey != ""

	// Log to stdout by default. Docker Compose sets LOG_PATH=/data/apiman.log
	// explicitly for persistent file logging. A local `go run` should not
	// require /data to exist; if an explicit file cannot be opened we warn and
	// continue with stdout rather than failing the whole server.
	logPath := os.Getenv("LOG_PATH")
	var logOut io.Writer = os.Stdout
	if logPath != "" {
		f, err := os.OpenFile(logPath, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o644)
		if err != nil {
			log.Printf("warning: cannot open log file %s: %v; continuing with stdout only", logPath, err)
		} else {
			defer f.Close()
			logOut = io.MultiWriter(os.Stdout, f)
		}
	}
	log.SetOutput(logOut)
	log.SetFlags(log.LstdFlags | log.LUTC)

	st, err := store.Open(dbPath)
	if err != nil {
		log.Fatalf("open store: %v", err)
	}
	defer st.Close()

	handler := api.NewRouter(st, token)
	srv := &http.Server{
		Addr:              addr,
		Handler:           handler,
		ReadHeaderTimeout: 5 * time.Second,
	}

	go func() {
		scheme := "http"
		if useTLS {
			scheme = "https"
		}
		log.Printf("apiman server v%s listening on %s (%s, db: %s)",
			version.Version, addr, scheme, dbPath)
		var err error
		if useTLS {
			err = srv.ListenAndServeTLS(tlsCert, tlsKey)
		} else {
			err = srv.ListenAndServe()
		}
		if err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Fatalf("listen: %v", err)
		}
	}()

	// Optional extra listeners when TLS is on:
	//   HTTP_ADDR     - keep serving the API over plain HTTP (native clients)
	//   REDIRECT_ADDR - send plain HTTP to the HTTPS port (browsers)
	// They must use different ports if both are set.
	var extraServers []*http.Server
	startExtra := func(name, listenAddr string, h http.Handler) {
		extra := &http.Server{
			Addr:              listenAddr,
			Handler:           h,
			ReadHeaderTimeout: 5 * time.Second,
		}
		extraServers = append(extraServers, extra)
		go func() {
			log.Printf("apiman %s listening on %s", name, listenAddr)
			if err := extra.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
				log.Printf("%s listen: %v", name, err)
			}
		}()
	}
	if useTLS {
		if httpAddr := os.Getenv("HTTP_ADDR"); httpAddr != "" {
			startExtra("http (native clients)", httpAddr, handler)
		}
		if redirectAddr := os.Getenv("REDIRECT_ADDR"); redirectAddr != "" {
			startExtra("http->https redirect", redirectAddr, httpsRedirect(addr))
		}
	}

	// Graceful shutdown on Ctrl-C / SIGTERM (Docker stop).
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	<-ctx.Done()
	shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	for _, extra := range extraServers {
		if err := extra.Shutdown(shutdownCtx); err != nil {
			log.Printf("extra listener shutdown: %v", err)
		}
	}
	if err := srv.Shutdown(shutdownCtx); err != nil {
		log.Printf("shutdown: %v", err)
	}
	log.Println("apiman server stopped")
}

// httpsRedirect sends every plain-HTTP request to the same host on the
// HTTPS port. Only used when TLS is enabled and REDIRECT_ADDR is set.
func httpsRedirect(httpsAddr string) http.Handler {
	_, httpsPort, err := net.SplitHostPort(httpsAddr)
	if err != nil || httpsPort == "" {
		httpsPort = "443"
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		host := r.Host
		if h, _, err := net.SplitHostPort(r.Host); err == nil {
			host = h
		}
		target := "https://" + net.JoinHostPort(host, httpsPort) + r.URL.RequestURI()
		http.Redirect(w, r, target, http.StatusPermanentRedirect)
	})
}

func envOr(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}
