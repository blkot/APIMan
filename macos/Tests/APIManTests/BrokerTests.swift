import APIManCore
import XCTest
@testable import APIMan

@MainActor
final class BrokerTests: XCTestCase {
    func testPermissionStoreRegistrationScopesAndRevocation() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("apiman-permission-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = PermissionStore(fileURL: url)
        let identity = ClientIdentity(pid: 42, name: "TestApp",
                                      bundleId: "com.example.test", teamId: "TEAM123",
                                      requirement: "identifier \"com.example.test\"",
                                      executablePath: "/Applications/TestApp.app",
                                      signed: true)

        let record = store.registerClient(identity, scopes: [.metadataRead, .secretRead])
        XCTAssertEqual(record.id, "com.example.test")
        XCTAssertEqual(store.client(id: record.id)?.scopes.count, 2)

        store.updateScopes(clientId: record.id, scopes: [.metadataRead, .clientAdmin])
        XCTAssertEqual(Set(store.client(id: record.id)?.scopes ?? []),
                       Set([.metadataRead, .clientAdmin]))

        store.revokeClient(id: record.id)
        XCTAssertEqual(store.client(id: record.id)?.isRevoked, true)

        let event = AuditEvent(clientId: record.id, clientName: "TestApp",
                               action: BrokerAction.leaseSecret.rawValue,
                               secretId: "secret-1", platform: "OpenAI",
                               label: "prod", result: "allowed",
                               authMethod: "deviceOwnerAuthentication", durationMs: 12)
        store.record(event)
        XCTAssertEqual(store.auditEvents(limit: 10).first?.secretId, "secret-1")
    }

    func testWireProtocolRoundtrip() throws {
        let request = BrokerRequest(action: .leaseSecret, secretId: "abc", ttlSeconds: 30)
        let data = try BrokerProtocol.encode(request)
        let decoded = try BrokerProtocol.decode(BrokerRequest.self, from: data)
        XCTAssertEqual(decoded.action, .leaseSecret)
        XCTAssertEqual(decoded.secretId, "abc")
        XCTAssertEqual(decoded.ttlSeconds, 30)
        XCTAssertEqual(decoded.protocolVersion, BrokerProtocol.version)
    }

    func testVaultItemWithoutPlaintextUsesMask() {
        let item = VaultItem(id: "1", platform: "OpenAI", label: "prod",
                             note: "", plaintext: nil)
        XCTAssertEqual(VaultModel.masked(item.plaintext), "••••••••")
    }
}

import Darwin

final class BrokerFrameTests: XCTestCase {
    func testLengthPrefixedFrameRoundtripOverSocketPair() throws {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer { close(fds[0]); close(fds[1]) }
        let payload = Data("hello-broker".utf8)
        try BrokerProtocol.writeFrame(payload, to: fds[0])
        let decoded = try BrokerProtocol.readFrame(from: fds[1])
        XCTAssertEqual(decoded, payload)
    }
}

final class ProfileStoreTests: XCTestCase {
    func testProfileStoreRoundtripAndValidation() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("apiman-profiles-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ProfileStore(fileURL: url)
        let profile = SecretProfile(
            name: "nbt",
            bindings: [
                ProfileBinding(entryId: "secret-openai", env: "NBT_LLM_OPENAI"),
                ProfileBinding(entryId: "secret-deepseek", env: "NBT_LLM_DEEPSEEK", required: false)
            ])
        let saved = try store.upsert(profile)
        XCTAssertEqual(store.all().count, 1)
        XCTAssertEqual(store.profile(named: "NBT")?.id, saved.id)
        XCTAssertEqual(store.profile(named: "nbt")?.bindings.count, 2)

        XCTAssertThrowsError(try store.upsert(SecretProfile(
            name: "invalid",
            bindings: [ProfileBinding(entryId: "x", env: "not-valid")])))
        XCTAssertThrowsError(try store.upsert(SecretProfile(
            name: "duplicate",
            bindings: [
                ProfileBinding(entryId: "a", env: "NBT_LLM_OPENAI"),
                ProfileBinding(entryId: "b", env: "NBT_LLM_OPENAI")
            ])))
    }

    func testProfileRequestRoundtrip() throws {
        let request = BrokerRequest(action: .executeProfile, ttlSeconds: 90, profile: "nbt")
        let data = try BrokerProtocol.encode(request)
        let decoded = try BrokerProtocol.decode(BrokerRequest.self, from: data)
        XCTAssertEqual(decoded.action, .executeProfile)
        XCTAssertEqual(decoded.profile, "nbt")
        XCTAssertEqual(decoded.ttlSeconds, 90)
    }
}

final class AppEnvironmentTests: XCTestCase {
    func testProductionBundleIdsShareDefaultNamespace() {
        XCTAssertEqual(AppEnvironment.namespace(forBundleId: "com.wangshenhao.APIMan"), "")
        XCTAssertEqual(AppEnvironment.namespace(forBundleId: "com.wangshenhao.APIMan.cli"), "")
    }

    func testTestBundleGetsIsolatedNamespace() {
        XCTAssertEqual(
            AppEnvironment.namespace(forBundleId: "com.wangshenhao.APIMan.test"),
            "test")
        XCTAssertEqual(
            AppEnvironment.namespace(forBundleId: "com.example.OtherApp"),
            "OtherApp")
    }
}
