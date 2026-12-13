// Package version exposes the backend release version embedded at build time.
package version

import (
	_ "embed"
	"strings"
)

//go:embed version.txt
var embedded string

// Version is the backend release version. Keep server/internal/version/version.txt
// as the source of truth for backend builds.
var Version = strings.TrimSpace(embedded)

const Component = "server"
