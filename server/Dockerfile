# Build stage
FROM golang:1.26-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
# CGO_ENABLED=0: pure-Go SQLite driver -> static binary, works on any arch
# (build for NAS with: docker build --platform linux/amd64 .)
RUN CGO_ENABLED=0 GOOS=linux go build -trimpath -ldflags="-s -w" -o /out/apiman ./cmd/server

# Runtime stage
FROM alpine:3.21
RUN apk add --no-cache tini
WORKDIR /app
COPY --from=build /out/apiman .
RUN mkdir -p /data
# Runs as root on purpose: /data is a bind mount whose ownership varies by
# NAS, and a non-root user can't create the SQLite/WAL files there -> the
# server would crash-loop on startup. It only stores ciphertext (E2E) and
# holds no secrets of its own, so dropping privileges buys little here.
EXPOSE 8080
VOLUME ["/data"]
ENTRYPOINT ["/sbin/tini", "--", "/app/apiman"]
