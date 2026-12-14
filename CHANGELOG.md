# Changelog

All notable changes to APIMan are documented here.

## [1.2.0] - 2026-12-14

### Added

- Local Touch ID / macOS password Key Broker over Unix domain socket.
- Per-client scopes, revocation, and audit logging.
- Multi-key launch profiles and `apiman exec --profile`.
- Signed `apiman` CLI for metadata, leases, profiles, clients, and audits.
- On-demand key decryption with Keychain user-presence protection.
- macOS app icon and unified backend/web/app version display.
- Experimental OpenCode provider management:
  - management-key validation;
  - child key create/list/revoke;
  - lifecycle metadata and profile binding.
- Isolated test app namespace for safe end-to-end provider testing.
- Deployment, development, broker, security, and provider documentation.

### Security

- Moved server API token from `UserDefaults` to Keychain.
- Added ad-hoc signing fallback when Keychain access-control entitlement is unavailable.
- Added scoped server client tokens with hashed storage and audit logs.
