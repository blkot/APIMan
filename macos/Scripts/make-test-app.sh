#!/usr/bin/env bash
# Build an isolated APIMan test app. It uses a distinct bundle id so macOS
# UserDefaults, Keychain services, Application Support, logs, and the broker
# socket are separate from the production APIMan.app.
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME=APIManTest \
BUNDLE_ID=com.wangshenhao.APIMan.test \
DIST_DIR=dist-test \
  ./Scripts/make-app.sh
