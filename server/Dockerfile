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
RUN adduser -D -u 10001 app && mkdir -p /data && chown app:app /data
WORKDIR /app
COPY --from=build /out/apiman .
USER app
EXPOSE 8080
VOLUME ["/data"]
ENTRYPOINT ["/app/apiman"]
