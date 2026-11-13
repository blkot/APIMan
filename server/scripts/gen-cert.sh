#!/usr/bin/env bash
# Generate a self-signed TLS certificate for LAN access to the APIMan Web UI.
#
#   ./scripts/gen-cert.sh 192.168.1.10 nas.local
#
# Writes certs/cert.pem and certs/key.pem (certs/ is gitignored). Install
# certs/cert.pem as a trusted certificate on the devices that will open the
# Web UI, or just accept the browser warning once per device.
set -euo pipefail
cd "$(dirname "$0")/.."

OUT_DIR="${OUT_DIR:-certs}"
DAYS="${DAYS:-825}"

if [ "$#" -eq 0 ]; then
  echo "usage: $0 <ip-or-hostname> [more...]" >&2
  echo "example: $0 192.168.1.10 nas.local" >&2
  exit 2
fi

SAN="DNS:localhost,IP:127.0.0.1"
add_san() {
  case ",$SAN," in
    *",$1,"*) ;;
    *) SAN="$SAN,$1" ;;
  esac
}

PRIMARY="$1"
for name in "$@"; do
  if [[ "$name" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    add_san "IP:$name"
  else
    add_san "DNS:$name"
  fi
done

mkdir -p "$OUT_DIR"
OUT_ABS="$(cd "$OUT_DIR" && pwd)"
umask 077
openssl req -x509 -newkey rsa:2048 -sha256 -nodes \
  -keyout "$OUT_ABS/key.pem" \
  -out "$OUT_ABS/cert.pem" \
  -days "$DAYS" \
  -subj "/CN=$PRIMARY" \
  -addext "subjectAltName=$SAN" \
  -addext "keyUsage=digitalSignature,keyEncipherment" \
  -addext "extendedKeyUsage=serverAuth" >/dev/null 2>&1
chmod 600 "$OUT_ABS/key.pem"

echo "Generated:"
echo "  cert: $OUT_ABS/cert.pem"
echo "  key:  $OUT_ABS/key.pem"
echo "SAN: $SAN"
echo
echo "Start the server with:"
echo "  ADDR=:8443 TLS_CERT=$OUT_ABS/cert.pem TLS_KEY=$OUT_ABS/key.pem \\"
echo "  HTTP_ADDR=:8080 API_TOKEN=<your-token> go run ./cmd/server"
echo
echo "Then open https://$PRIMARY:8443/ and accept/trust the certificate on the device."
