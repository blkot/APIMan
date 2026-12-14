import APIManCore
import XCTest

final class OpenCodeAPITests: XCTestCase {
    private final class MockURLProtocol: URLProtocol {
        static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let handler = Self.handler else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            do {
                let (response, data) = try handler(request)
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }

        override func stopLoading() {}
    }

    private func makeClient() -> OpenCodeAPIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return OpenCodeAPIClient(
            baseURL: URL(string: "https://opencode.test")!,
            session: URLSession(configuration: config))
    }

    private func response(_ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: "https://opencode.test/console/api/v2/me")!,
                        statusCode: status, httpVersion: nil, headerFields: nil)!
    }

    func testServiceAccountManagementKeyValidation() async throws {
        MockURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer oc_sk_test")
            let json = """
            {
              "workspace": {"id": "wrk_123", "name": "Test Workspace"},
              "credential": {
                "kind": "service_key",
                "service_account": {"id": "svcacct_123", "name": "APIMan"},
                "key_id": "key_123",
                "key_prefix": "oc_sk_abcdef123456",
                "expires_at": "2027-01-01T00:00:00Z"
              },
              "effective_role": "admin",
              "permissions": "restricted",
              "scopes": ["models:request", "keys:write"],
              "links": {}
            }
            """
            return (self.response(200), Data(json.utf8))
        }
        let result = try await makeClient().validateManagementKey("oc_sk_test")
        XCTAssertEqual(result.workspaceName, "Test Workspace")
        XCTAssertEqual(result.serviceAccountName, "APIMan")
        XCTAssertEqual(result.serviceAccountId, "svcacct_123")
        XCTAssertTrue(result.isServiceAccountKey)
        XCTAssertTrue(result.canIssueKeys)
        XCTAssertTrue(result.canRequestModels)
    }

    func testPersonalKeyIsRejected() async throws {
        MockURLProtocol.handler = { _ in
            let json = """
            {
              "workspace": {"id": "wrk_123", "name": "Test Workspace"},
              "credential": {
                "kind": "personal_key",
                "user": {"id": "user_123", "email": "test@example.com"},
                "key_id": "key_123",
                "key_prefix": "oc_sk_abcdef123456",
                "expires_at": null
              },
              "effective_role": "admin",
              "permissions": "all",
              "scopes": ["keys:write"],
              "links": {}
            }
            """
            return (self.response(200), Data(json.utf8))
        }
        do {
            _ = try await makeClient().validateManagementKey("oc_sk_test")
            XCTFail("expected personal key to be rejected")
        } catch let error as OpenCodeAPIError {
            guard case .notServiceAccount(let kind) = error else {
                return XCTFail("unexpected error: \(error)")
            }
            XCTAssertEqual(kind, "personal_key")
        }
    }

    func testManagementKeyWithoutKeysWriteIsReported() async throws {
        MockURLProtocol.handler = { _ in
            let json = """
            {
              "workspace": {"id": "wrk_123", "name": "Test Workspace"},
              "credential": {
                "kind": "service_key",
                "service_account": {"id": "svcacct_123", "name": "APIMan"},
                "key_id": "key_123",
                "key_prefix": "oc_sk_abcdef123456",
                "expires_at": null
              },
              "effective_role": "admin",
              "permissions": "restricted",
              "scopes": ["models:request"],
              "links": {}
            }
            """
            return (self.response(200), Data(json.utf8))
        }
        let result = try await makeClient().validateManagementKey("oc_sk_test")
        XCTAssertFalse(result.canIssueKeys)
    }
}

extension OpenCodeAPITests {
    func testConsoleEndpointProbeUsesBearerWithoutCookies() async throws {
        MockURLProtocol.handler = { request in
            if request.url?.path == "/console/api/v2/me" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer oc_sk_test")
                let json = """
                {
                  "workspace": {"id": "wrk_123", "name": "Test Workspace"},
                  "credential": {
                    "kind": "service_key",
                    "service_account": {"id": "svcacct_123", "name": "APIMan"},
                    "key_id": "key_123",
                    "key_prefix": "oc_sk_abcdef123456",
                    "expires_at": null
                  },
                  "effective_role": "admin",
                  "permissions": "restricted",
                  "scopes": ["models:request", "keys:write"],
                  "links": {}
                }
                """
                return (self.response(200), Data(json.utf8))
            }
            XCTAssertEqual(request.url?.path,
                           "/console/api/service-accounts/svcacct_123/keys")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-org-id"), "wrk_123")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer oc_sk_test")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            if request.httpMethod == "GET" {
                return (self.response(200), Data("{\"keys\":[]}".utf8))
            }
            if request.httpMethod == "OPTIONS" {
                return (self.response(204), Data())
            }
            XCTFail("unexpected method \(request.httpMethod ?? "nil")")
            return (self.response(500), Data())
        }

        let output = try await makeClient().probeConsoleManagementAccess(token: "oc_sk_test")
        XCTAssertEqual(output.validation.serviceAccountId, "svcacct_123")
        XCTAssertEqual(output.probes.map(\.method), ["GET", "OPTIONS"])
        XCTAssertTrue(output.probes.allSatisfy { $0.ok })
        XCTAssertEqual(output.probes.first?.responseKind, "object")
    }
}

extension OpenCodeAPITests {
    private func meJSON(scopes: [String] = ["models:request", "keys:write"]) -> Data {
        let scopeJSON = scopes.map { "\"\($0)\"" }.joined(separator: ",")
        return Data("""
        {
          "workspace": {"id": "wrk_123", "name": "Test Workspace"},
          "credential": {
            "kind": "service_key",
            "service_account": {"id": "svcacct_123", "name": "APIMan"},
            "key_id": "key_123",
            "key_prefix": "oc_sk_abcdef123456",
            "expires_at": null
          },
          "effective_role": "admin",
          "permissions": "restricted",
          "scopes": [\(scopeJSON)],
          "links": {}
        }
        """.utf8)
    }

    func testCreateAndRevokeKeyContract() async throws {
        MockURLProtocol.handler = { request in
            if request.url?.path == "/console/api/v2/me" {
                return (self.response(200), self.meJSON())
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Origin"), "https://opencode.ai")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-org-id"), "wrk_123")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer oc_sk_test")
            if request.url?.path == "/console/api/service-accounts/svcacct_123/keys" {
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                let json = """
                {
                  "key": {
                    "id": "sk_child",
                    "name": "NBT-Production",
                    "permissions": "restricted",
                    "scopes": ["models:read", "models:request"],
                    "expiresAt": "2026-12-15T11:09:08.000Z"
                  },
                  "token": "oc_sk_child_token"
                }
                """
                return (self.response(200), Data(json.utf8))
            }
            if request.url?.path == "/console/api/service-accounts/keys/sk_child/revoke" {
                XCTAssertEqual(request.httpMethod, "POST")
                return (self.response(200), Data("{\"ok\":true}".utf8))
            }
            XCTFail("unexpected request path: \(request.url?.path ?? "nil")")
            return (self.response(500), Data())
        }

        let client = makeClient()
        let issued = try await client.issueKey(
            managementToken: "oc_sk_test",
            name: "NBT-Production",
            scopes: ["models:read", "models:request"],
            expiresAt: "2026-12-15T11:09:07.627Z")
        XCTAssertEqual(issued.providerKeyId, "sk_child")
        XCTAssertEqual(issued.token, "oc_sk_child_token")
        XCTAssertEqual(issued.scopes, ["models:read", "models:request"])

        try await client.revokeKey(managementToken: "oc_sk_test", providerKeyId: "sk_child")
    }
}

final class IssuedCredentialStoreTests: XCTestCase {
    func testIssuedCredentialStoreLifecycle() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("apiman-issued-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = IssuedCredentialStore(fileURL: url)
        let record = IssuedCredentialRecord(
            id: "entry-1", provider: "opencode",
            parentIssuerEntryId: "issuer-1", providerKeyId: "sk_child",
            name: "NBT-Production", scopes: ["models:read"],
            expiresAt: "2026-12-15T11:09:08.000Z")
        store.upsert(record)
        XCTAssertEqual(store.all().count, 1)
        XCTAssertEqual(store.record(id: "entry-1")?.providerKeyId, "sk_child")
        store.markRevoked(id: "entry-1")
        XCTAssertNotNil(store.record(id: "entry-1")?.revokedAt)
        store.remove(id: "entry-1")
        XCTAssertTrue(store.all().isEmpty)
    }
}

extension OpenCodeAPITests {
    func testServiceAccountSnapshot() async throws {
        MockURLProtocol.handler = { request in
            if request.url?.path == "/console/api/v2/me" {
                return (self.response(200), self.meJSON())
            }
            if request.url?.path == "/console/api/service-accounts/svcacct_123" {
                let json = """
                {
                  "account": {"id": "svcacct_123", "name": "APIMan"},
                  "keys": [
                    {
                      "id": "sk_active",
                      "name": "NBT",
                      "permissions": "restricted",
                      "scopes": ["models:read", "models:request"],
                      "tokenHint": "oc_sk_abc...",
                      "status": "active",
                      "expiresAt": null,
                      "lastUsedAt": "2026-12-14T10:55:56.000Z",
                      "createdAt": "2026-12-14T10:51:28.000Z"
                    },
                    {
                      "id": "sk_revoked",
                      "name": "Old",
                      "permissions": "restricted",
                      "scopes": ["models:read"],
                      "tokenHint": "oc_sk_def...",
                      "status": "revoked",
                      "expiresAt": "2026-12-15T11:09:08.000Z",
                      "lastUsedAt": null,
                      "createdAt": "2026-12-14T11:09:08.000Z"
                    }
                  ]
                }
                """
                return (self.response(200), Data(json.utf8))
            }
            XCTFail("unexpected path: \(request.url?.path ?? "nil")")
            return (self.response(500), Data())
        }

        let snapshot = try await makeClient().serviceAccountSnapshot(
            managementToken: "oc_sk_test")
        XCTAssertEqual(snapshot.accountName, "APIMan")
        XCTAssertEqual(snapshot.keys.count, 2)
        XCTAssertEqual(snapshot.activeKeys.map(\.id), ["sk_active"])
        XCTAssertEqual(snapshot.revokedKeys.map(\.id), ["sk_revoked"])
    }
}
