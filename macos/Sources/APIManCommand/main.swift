import APIManCore
import Foundation

private let usage = """
apiman — 通过本地 APIMan Broker 访问 API Key

用法:
  apiman metadata [--platform <平台>] [--label <标签>]
  apiman get --id <id> [--ttl <秒>]
  apiman get --platform <平台> [--label <标签>] [--ttl <秒>]
  apiman exec --id <id> --env <变量名> -- <命令> [参数...]
  apiman exec --platform <平台> [--label <标签>] --env <变量名> -- <命令> [参数...]
  apiman exec --profile <名称> [--ttl <秒>] -- <命令> [参数...]
  apiman profiles
  apiman provider opencode check [--json] [--base-url <URL>] --stdin
  apiman provider opencode probe [--json] [--base-url <URL>] --stdin
  apiman provider opencode list [--json] [--base-url <URL>] --stdin
  apiman provider opencode issue --stdin --name <名称> --output-token-file <路径> \
      [--scopes models:read,models:request] [--expires-in-minutes 10] [--base-url <URL>] [--json]
  apiman provider opencode revoke --stdin --key-id <providerKeyId> [--base-url <URL>] [--json]
  apiman create --platform <平台> [--label <标签>] [--note <备注>] --value <key>
  apiman update --id <id> [--platform <平台>] [--label <标签>] [--note <备注>] --value <key>
  apiman delete --id <id>
  apiman clients
  apiman revoke-client --id <客户端 id>
  apiman audit [--limit <条数>]
  apiman ping

说明:
  - provider opencode check 独立调用 OpenCode /api/v2/me，不连接 APIMan Broker，
    不读取保险箱，也不会切换 APIMan App 的服务器配置。
  - provider opencode probe 额外对 Console 私有 key endpoint 做只读 GET/OPTIONS
    探测，帮助判断管理 Key 的 Bearer 认证是否可用于该 endpoint；不会 POST。
  - 管理 Key 建议通过 stdin 传入，避免进入 shell 历史：
      printf '%s' "$OPENCODE_MANAGEMENT_KEY" | apiman provider opencode check --stdin
  - 首次连接时 APIMan 会请求你授权该客户端。
  - 读取、创建、修改和删除 key 需要 Touch ID 或 macOS 密码。
  - lease 默认 60 秒，过期后需重新申请。
  - Broker 未运行时请先启动 APIMan.app。
"""

private func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

private func argumentValue(_ name: String, in args: [String]) -> String? {
    guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
    return args[index + 1]
}

private func hasFlag(_ name: String, in args: [String]) -> Bool {
    args.contains(name)
}

private func parseTTL(_ args: [String]) -> Int? {
    guard let raw = argumentValue("--ttl", in: args), let value = Int(raw) else { return nil }
    return min(max(value, 1), 300)
}

private func send(_ request: BrokerRequest) -> BrokerResponse {
    do {
        return try BrokerClient().send(request)
    } catch {
        fail(error.localizedDescription)
    }
}

private func printJSON<T: Encodable>(_ value: T) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? encoder.encode(value),
          let text = String(data: data, encoding: .utf8) else { return }
    print(text)
}

private func selectSecret(_ args: [String]) -> BrokerRequest {
    if let id = argumentValue("--id", in: args) {
        return BrokerRequest(action: .leaseSecret, secretId: id, ttlSeconds: parseTTL(args))
    }
    guard let platform = argumentValue("--platform", in: args) else {
        fail("必须提供 --id 或 --platform")
    }
    return BrokerRequest(action: .leaseSecret, platform: platform,
                         label: argumentValue("--label", in: args),
                         ttlSeconds: parseTTL(args))
}

private func launch(_ command: [String], environment: [String: String]) -> Never {
    let process = Process()
    // /usr/bin/env preserves normal PATH lookup for tools like python3/npm.
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = command
    process.environment = environment
    do {
        try process.run()
        process.waitUntilExit()
        exit(process.terminationStatus)
    } catch {
        fail("无法启动命令: \(error.localizedDescription)")
    }
}

private func runExec(_ args: [String]) {
    guard let separator = args.firstIndex(of: "--"), separator + 1 < args.count else {
        fail("exec 需要在 -- 后提供命令")
    }
    let command = Array(args[(separator + 1)...])
    let optionArgs = Array(args[..<separator])

    var environment = ProcessInfo.processInfo.environment

    if let profileName = argumentValue("--profile", in: optionArgs), !profileName.isEmpty {
        if argumentValue("--env", in: optionArgs) != nil {
            fail("使用 --profile 时，环境变量名由 Profile 定义，不能再传 --env")
        }
        let response = send(BrokerRequest(
            action: .executeProfile,
            purpose: "为子进程 \(command[0]) 注入启动配置 \(profileName)",
            ttlSeconds: parseTTL(optionArgs),
            profile: profileName))
        let leases = response.leases ?? []
        for lease in leases {
            guard let env = lease.env, !env.isEmpty else {
                fail("Broker 返回的 Profile lease 缺少环境变量名")
            }
            environment[env] = lease.value
        }
        launch(command, environment: environment)
    }

    guard let envName = argumentValue("--env", in: optionArgs), !envName.isEmpty else {
        fail("exec 需要 --env <变量名>，或使用 --profile <名称>")
    }
    let request = selectSecret(optionArgs)
    let response = send(BrokerRequest(action: .leaseSecret,
                                      secretId: request.secretId,
                                      platform: request.platform,
                                      label: request.label,
                                      purpose: "为子进程 \(command[0]) 注入 \(envName)",
                                      ttlSeconds: request.ttlSeconds))
    guard let lease = response.lease else { fail("Broker 未返回 lease") }
    environment[envName] = lease.value
    launch(command, environment: environment)
}

private struct OpenCodeCheckResult: Encodable {
    let workspaceId: String
    let workspaceName: String
    let serviceAccountId: String?
    let serviceAccountName: String?
    let credentialKind: String
    let effectiveRole: String
    let permissions: String?
    let scopes: [String]
    let canIssueKeys: Bool
    let canRequestModels: Bool
    let expiresAt: String?
}

private func readSecretFromStandardInput() -> String {
    let data = FileHandle.standardInput.readDataToEndOfFile()
    guard let text = String(data: data, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines),
          !text.isEmpty else {
        fail("未从 stdin 读取到 OpenCode 管理 Key")
    }
    return text
}

private func runOpenCodeCheck(_ args: [String]) {
    guard hasFlag("--stdin", in: args) else {
        fail("为避免 Key 进入 shell 历史，请使用 --stdin 传入管理 Key")
    }
    let key = readSecretFromStandardInput()
    let baseURL: URL
    if let raw = argumentValue("--base-url", in: args) {
        guard let url = URL(string: raw) else { fail("--base-url 无效") }
        baseURL = url
    } else {
        baseURL = URL(string: "https://opencode.ai")!
    }

    let semaphore = DispatchSemaphore(value: 0)
    var result: Result<OpenCodeValidation, Error>?
    Task {
        do {
            result = .success(try await OpenCodeAPIClient(baseURL: baseURL)
                .validateManagementKey(key))
        } catch {
            result = .failure(error)
        }
        semaphore.signal()
    }
    semaphore.wait()

    switch result {
    case .success(let validation):
        let summary = OpenCodeCheckResult(
            workspaceId: validation.workspaceId,
            workspaceName: validation.workspaceName,
            serviceAccountId: validation.serviceAccountId,
            serviceAccountName: validation.serviceAccountName,
            credentialKind: validation.credentialKind,
            effectiveRole: validation.effectiveRole,
            permissions: validation.permissions,
            scopes: validation.scopes,
            canIssueKeys: validation.canIssueKeys,
            canRequestModels: validation.canRequestModels,
            expiresAt: validation.expiresAt)
        if hasFlag("--json", in: args) {
            printJSON(summary)
        } else {
            print("OpenCode management key: VALID")
            print("workspace: \(validation.workspaceName) (\(validation.workspaceId))")
            print("service account: \(validation.serviceAccountName ?? "—") (\(validation.serviceAccountId ?? "—"))")
            print("credential kind: \(validation.credentialKind)")
            print("effective role: \(validation.effectiveRole)")
            print("permissions: \(validation.permissions ?? "—")")
            print("scopes: \(validation.scopes.joined(separator: ", "))")
            print("can issue keys: \(validation.canIssueKeys ? "yes" : "NO")")
            print("can request models: \(validation.canRequestModels ? "yes" : "NO")")
            print("expires at: \(validation.expiresAt ?? "never")")
        }
        if !validation.canIssueKeys {
            fail("管理 Key 缺少 keys:write；当前凭据不能用于自动签发", code: 2)
        }
        if !validation.canRequestModels {
            fputs("warning: 管理 Key 不包含 models:request/models:read；如果它还要直接调用模型，请补上对应权限。\n", stderr)
        }
    case .failure(let error):
        fail(error.localizedDescription)
    case .none:
        fail("OpenCode 请求未返回结果")
    }
}

private struct OpenCodeProbeOutput: Encodable {
    let validation: OpenCodeCheckResult
    let probes: [OpenCodeConsoleProbe]
}

private func runOpenCodeProbe(_ args: [String]) {
    guard hasFlag("--stdin", in: args) else {
        fail("为避免 Key 进入 shell 历史，请使用 --stdin 传入管理 Key")
    }
    let key = readSecretFromStandardInput()
    let baseURL: URL
    if let raw = argumentValue("--base-url", in: args) {
        guard let url = URL(string: raw) else { fail("--base-url 无效") }
        baseURL = url
    } else {
        baseURL = URL(string: "https://opencode.ai")!
    }

    let semaphore = DispatchSemaphore(value: 0)
    var result: Result<(OpenCodeValidation, [OpenCodeConsoleProbe]), Error>?
    Task {
        do {
            let output = try await OpenCodeAPIClient(baseURL: baseURL)
                .probeConsoleManagementAccess(token: key)
            result = .success((output.validation, output.probes))
        } catch {
            result = .failure(error)
        }
        semaphore.signal()
    }
    semaphore.wait()

    switch result {
    case .success(let (validation, probes)):
        let summary = OpenCodeCheckResult(
            workspaceId: validation.workspaceId,
            workspaceName: validation.workspaceName,
            serviceAccountId: validation.serviceAccountId,
            serviceAccountName: validation.serviceAccountName,
            credentialKind: validation.credentialKind,
            effectiveRole: validation.effectiveRole,
            permissions: validation.permissions,
            scopes: validation.scopes,
            canIssueKeys: validation.canIssueKeys,
            canRequestModels: validation.canRequestModels,
            expiresAt: validation.expiresAt)
        if hasFlag("--json", in: args) {
            printJSON(OpenCodeProbeOutput(validation: summary, probes: probes))
        } else {
            print("OpenCode management key: VALID")
            print("service account: \(validation.serviceAccountName ?? "—") (\(validation.serviceAccountId ?? "—"))")
            print("workspace: \(validation.workspaceName) (\(validation.workspaceId))")
            print("scopes: \(validation.scopes.joined(separator: ", "))")
            print("")
            print("Console key endpoint read-only probes (Bearer auth, no cookies):")
            for probe in probes {
                let outcome = probe.ok ? "OK" : "FAILED"
                print("\(probe.method) -> \(probe.status) \(outcome)")
                if let kind = probe.responseKind {
                    print("  response kind: \(kind)\(probe.itemCount.map { " (items: \($0))" } ?? "")")
                }
                if let allow = probe.allow {
                    print("  allow: \(allow)")
                }
                if let code = probe.errorCode {
                    print("  error code: \(code)")
                }
                if let message = probe.errorMessage {
                    print("  error message: \(message)")
                }
                if let hint = probe.errorHint {
                    print("  hint: \(hint)")
                }
            }
        }
        if !validation.canIssueKeys {
            fail("管理 Key 缺少 keys:write", code: 2)
        }
    case .failure(let error):
        fail(error.localizedDescription)
    case .none:
        fail("OpenCode 探测未返回结果")
    }
}

private struct OpenCodeKeySummary: Encodable {
    let id: String
    let name: String
    let status: String
    let scopes: [String]
    let expiresAt: String?
    let lastUsedAt: String?
}

private struct OpenCodeListOutput: Encodable {
    let accountId: String
    let accountName: String
    let activeKeys: Int
    let totalKeys: Int
    let keys: [OpenCodeKeySummary]
}

private func runOpenCodeList(_ args: [String]) {
    guard hasFlag("--stdin", in: args) else {
        fail("为避免 Key 进入 shell 历史，请使用 --stdin 传入管理 Key")
    }
    let key = readSecretFromStandardInput()
    let baseURL: URL
    if let raw = argumentValue("--base-url", in: args) {
        guard let url = URL(string: raw) else { fail("--base-url 无效") }
        baseURL = url
    } else {
        baseURL = URL(string: "https://opencode.ai")!
    }

    let semaphore = DispatchSemaphore(value: 0)
    var result: Result<OpenCodeServiceAccountSnapshot, Error>?
    Task {
        do {
            result = .success(try await OpenCodeAPIClient(baseURL: baseURL)
                .serviceAccountSnapshot(managementToken: key))
        } catch {
            result = .failure(error)
        }
        semaphore.signal()
    }
    semaphore.wait()

    switch result {
    case .success(let snapshot):
        let output = OpenCodeListOutput(
            accountId: snapshot.accountId,
            accountName: snapshot.accountName,
            activeKeys: snapshot.activeKeys.count,
            totalKeys: snapshot.keys.count,
            keys: snapshot.keys.map {
                OpenCodeKeySummary(
                    id: $0.id, name: $0.name, status: $0.status,
                    scopes: $0.scopes, expiresAt: $0.expiresAt,
                    lastUsedAt: $0.lastUsedAt)
            })
        if hasFlag("--json", in: args) {
            printJSON(output)
        } else {
            print("service account: \(snapshot.accountName) (\(snapshot.accountId))")
            print("active / total: \(snapshot.activeKeys.count) / \(snapshot.keys.count)")
            for key in snapshot.keys {
                print("")
                print("\(key.status.uppercased())  \(key.name)")
                print("  id: \(key.id)")
                print("  scopes: \(key.scopes.joined(separator: ", "))")
                print("  expires: \(key.expiresAt ?? "never")")
                print("  last used: \(key.lastUsedAt ?? "never")")
            }
        }
    case .failure(let error):
        fail(error.localizedDescription)
    case .none:
        fail("OpenCode 列表请求未返回结果")
    }
}

private struct OpenCodeRevokeCLIOutput: Encodable {
    let ok: Bool
    let providerKeyId: String
}

private struct OpenCodeIssueCLIOutput: Encodable {
    let providerKeyId: String
    let name: String
    let scopes: [String]
    let expiresAt: String?
    let tokenFile: String
}

private func requireOption(_ name: String, in args: [String]) -> String {
    guard let value = argumentValue(name, in: args), !value.isEmpty else {
        fail("缺少参数 \(name)")
    }
    return value
}

private func parseBaseURL(_ args: [String]) -> URL {
    if let raw = argumentValue("--base-url", in: args) {
        guard let url = URL(string: raw) else { fail("--base-url 无效") }
        return url
    }
    return URL(string: "https://opencode.ai")!
}

private func runOpenCodeIssue(_ args: [String]) {
    guard hasFlag("--stdin", in: args) else {
        fail("为避免 Key 进入 shell 历史，请使用 --stdin 传入管理 Key")
    }
    let managementToken = readSecretFromStandardInput()
    let name = requireOption("--name", in: args)
    let outputPath = requireOption("--output-token-file", in: args)
    let scopeRaw = argumentValue("--scopes", in: args) ?? "models:read,models:request"
    let scopes = scopeRaw.split(separator: ",").map {
        $0.trimmingCharacters(in: .whitespacesAndNewlines)
    }.filter { !$0.isEmpty }
    guard !scopes.isEmpty else { fail("--scopes 不能为空") }
    let minutes = argumentValue("--expires-in-minutes", in: args).flatMap(Int.init) ?? 10
    guard minutes > 0 && minutes <= 525_600 else {
        fail("--expires-in-minutes 必须在 1–525600 之间")
    }
    let expiresAt = ISO8601DateFormatter.apiman.string(
        from: Date().addingTimeInterval(TimeInterval(minutes * 60)))

    let semaphore = DispatchSemaphore(value: 0)
    var result: Result<OpenCodeIssuedKey, Error>?
    Task {
        do {
            result = .success(try await OpenCodeAPIClient(baseURL: parseBaseURL(args))
                .issueKey(managementToken: managementToken, name: name,
                          scopes: scopes, expiresAt: expiresAt))
        } catch {
            result = .failure(error)
        }
        semaphore.signal()
    }
    semaphore.wait()

    switch result {
    case .success(let issued):
        let url = URL(fileURLWithPath: outputPath)
        do {
            try Data((issued.token + "\n").utf8).write(to: url, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600],
                                                  ofItemAtPath: url.path)
        } catch {
            fail("Key 已创建，但写入 token 文件失败：\(error.localizedDescription)\nproviderKeyId=\(issued.providerKeyId)")
        }
        let output = OpenCodeIssueCLIOutput(
            providerKeyId: issued.providerKeyId, name: issued.name,
            scopes: issued.scopes, expiresAt: issued.expiresAt,
            tokenFile: outputPath)
        if hasFlag("--json", in: args) {
            printJSON(output)
        } else {
            print("OpenCode child key created")
            print("providerKeyId: \(issued.providerKeyId)")
            print("name: \(issued.name)")
            print("scopes: \(issued.scopes.joined(separator: ", "))")
            print("expiresAt: \(issued.expiresAt ?? expiresAt)")
            print("token file: \(outputPath) (mode 0600)")
            print("请立即使用 provider opencode revoke 撤销测试 Key。")
        }
    case .failure(let error):
        fail(error.localizedDescription)
    case .none:
        fail("OpenCode 签发请求未返回结果")
    }
}

private func runOpenCodeRevoke(_ args: [String]) {
    guard hasFlag("--stdin", in: args) else {
        fail("为避免 Key 进入 shell 历史，请使用 --stdin 传入管理 Key")
    }
    let managementToken = readSecretFromStandardInput()
    let keyId = requireOption("--key-id", in: args)

    let semaphore = DispatchSemaphore(value: 0)
    var result: Result<Void, Error>?
    Task {
        do {
            try await OpenCodeAPIClient(baseURL: parseBaseURL(args))
                .revokeKey(managementToken: managementToken, providerKeyId: keyId)
            result = .success(())
        } catch {
            result = .failure(error)
        }
        semaphore.signal()
    }
    semaphore.wait()

    switch result {
    case .success:
        if hasFlag("--json", in: args) {
            printJSON(OpenCodeRevokeCLIOutput(ok: true, providerKeyId: keyId))
        } else {
            print("OpenCode child key revoked: \(keyId)")
        }
    case .failure(let error):
        fail(error.localizedDescription)
    case .none:
        fail("OpenCode 撤销请求未返回结果")
    }
}

extension ISO8601DateFormatter {
    static let apiman: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else {
    print(usage)
    exit(0)
}

switch command {
case "help", "--help", "-h":
    print(usage)

case "ping":
    let response = send(BrokerRequest(action: .ping))
    print("APIMan Broker 可用，协议版本 \(response.protocolVersion)")

case "metadata":
    let response = send(BrokerRequest(
        action: .listMetadata,
        platform: argumentValue("--platform", in: args),
        label: argumentValue("--label", in: args)))
    printJSON(response.items ?? [])

case "get":
    let response = send(selectSecret(args))
    guard let lease = response.lease else { fail("Broker 未返回 lease") }
    print(lease.value)

case "exec":
    runExec(args)

case "profiles":
    let response = send(BrokerRequest(action: .listProfiles))
    printJSON(response.profiles ?? [])

case "provider":
    guard args.count >= 3, args[1] == "opencode" else {
        fail("未知 provider 命令；当前支持：provider opencode check|probe")
    }
    switch args[2] {
    case "check":
        runOpenCodeCheck(Array(args.dropFirst(3)))
    case "probe":
        runOpenCodeProbe(Array(args.dropFirst(3)))
    case "list":
        runOpenCodeList(Array(args.dropFirst(3)))
    case "issue":
        runOpenCodeIssue(Array(args.dropFirst(3)))
    case "revoke":
        runOpenCodeRevoke(Array(args.dropFirst(3)))
    default:
        fail("未知 provider opencode 命令；当前支持：check、probe、list、issue、revoke")
    }

case "create":
    guard let platform = argumentValue("--platform", in: args),
          let value = argumentValue("--value", in: args) else {
        fail("create 需要 --platform 和 --value")
    }
    let response = send(BrokerRequest(
        action: .createSecret,
        platform: platform,
        label: argumentValue("--label", in: args),
        value: value,
        note: argumentValue("--note", in: args)))
    guard let item = response.items?.first else { fail("Broker 未返回新建条目") }
    printJSON(item)

case "update":
    guard let id = argumentValue("--id", in: args),
          let value = argumentValue("--value", in: args) else {
        fail("update 需要 --id 和 --value")
    }
    let response = send(BrokerRequest(
        action: .updateSecret,
        secretId: id,
        platform: argumentValue("--platform", in: args),
        label: argumentValue("--label", in: args),
        value: value,
        note: argumentValue("--note", in: args)))
    guard let item = response.items?.first else { fail("Broker 未返回更新条目") }
    printJSON(item)

case "delete":
    guard let id = argumentValue("--id", in: args) else { fail("delete 需要 --id") }
    _ = send(BrokerRequest(action: .deleteSecret, secretId: id))
    print("已删除")

case "clients":
    let response = send(BrokerRequest(action: .listClients))
    printJSON(response.clients ?? [])

case "revoke-client":
    guard let id = argumentValue("--id", in: args) else { fail("revoke-client 需要 --id") }
    _ = send(BrokerRequest(action: .revokeClient, clientId: id))
    print("已撤销")

case "audit":
    let response = send(BrokerRequest(action: .listAudit))
    let events = response.audit ?? []
    let limit = argumentValue("--limit", in: args).flatMap(Int.init) ?? events.count
    printJSON(Array(events.prefix(max(0, limit))))

default:
    fail("未知命令: \(command)\n\n\(usage)")
}
