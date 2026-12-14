import APIManCore
import SwiftUI

struct ProviderManagementTab: View {
    @EnvironmentObject var vault: VaultModel
    @State private var managementKey = ""
    @State private var label = "OpenCode APIMan"
    @State private var validation: OpenCodeValidation?
    @State private var statusMessage: String?
    @State private var statusIsError = false
    @State private var working = false
    @State private var revision = 0
    @State private var selectedIssuer: VaultItem?
    @State private var remoteSnapshots: [String: OpenCodeServiceAccountSnapshot] = [:]
    @State private var checkingIssuerID: String?

    private var issuedRecords: [IssuedCredentialRecord] {
        _ = revision
        return vault.issuedCredentials.all()
    }

    private var issuerItems: [VaultItem] {
        _ = revision
        return vault.items
            .filter { $0.kind == .issuer }
            .sorted { $0.platform.localizedCaseInsensitiveCompare($1.platform) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("供应商管理")
                    .font(.title2.weight(.semibold))
                Text("验证并保存不可通过 Broker / Profile 释放的供应商管理凭据")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            GroupBox("OpenCode Service Account") {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("凭据名称", text: $label)
                        .textFieldStyle(.roundedBorder)
                    SecureField("Service Account 管理 Key（oc_sk_...）", text: $managementKey)
                        .textFieldStyle(.roundedBorder)

                    Text("需要 Custom 权限，并包含 Models: Request 与 This account’s API keys: Write。管理 Key 只保存在保险箱中，不会出现在 Broker 元数据、启动配置或 apiman exec 中。")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack {
                        Button(working ? "验证中…" : "验证并保存") {
                            validateAndSave()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(working || managementKey.isEmpty || label.trimmingCharacters(in: .whitespaces).isEmpty)

                        if let validation {
                            Text(validation.canIssueKeys ? "已验证：可签发" : "已验证：缺少 keys:write")
                                .font(.caption)
                                .foregroundStyle(validation.canIssueKeys ? .green : .orange)
                        }
                    }

                    if let validation {
                        validationView(validation)
                    }

                    if let statusMessage {
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundStyle(statusIsError ? .red : .green)
                    }
                }
                .padding(8)
            }

            Text("管理凭据只用于 APIMan 内部签发/撤销，不会通过 Broker、Profile 或 apiman exec 释放。当前自动签发使用 OpenCode Console 的未公开接口，属于实验功能。")
                .font(.caption)
                .foregroundStyle(.orange)

            Divider()

            Text("已保存的管理凭据")
                .font(.headline)
            if issuerItems.isEmpty {
                Text("暂无管理凭据")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                List {
                    ForEach(issuerItems) { item in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.label.isEmpty ? item.platform : item.label)
                                    .font(.headline)
                                Text(item.note)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(4)
                                Text("不可释放给 Broker / Profile")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                                if let snapshot = remoteSnapshots[item.id] {
                                    Text("远端 \(snapshot.activeKeys.count) active / \(snapshot.keys.count) total")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button(checkingIssuerID == item.id ? "检查中…" : "检查远端") {
                                checkingIssuerID = item.id
                                Task {
                                    do {
                                        remoteSnapshots[item.id] = try await vault
                                            .refreshOpenCodeServiceAccount(issuer: item)
                                        statusMessage = "已刷新远端 Key 状态"
                                        statusIsError = false
                                    } catch {
                                        statusMessage = error.localizedDescription
                                        statusIsError = true
                                    }
                                    checkingIssuerID = nil
                                    revision += 1
                                }
                            }
                            .disabled(checkingIssuerID != nil)
                            Button("签发 Key") {
                                selectedIssuer = item
                            }
                            .buttonStyle(.borderedProminent)
                            Button("删除", role: .destructive) {
                                Task {
                                    await vault.delete(item)
                                    revision += 1
                                }
                            }
                            .disabled(issuedRecords.contains {
                                $0.parentIssuerEntryId == item.id && $0.revokedAt == nil
                            })
                        }
                    }
                }
                .listStyle(.inset)
            }

            Divider()

            Text("已签发凭据")
                .font(.headline)
            if issuedRecords.isEmpty {
                Text("暂无由 APIMan 自动签发的凭据")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                List {
                    ForEach(issuedRecords) { record in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(record.name)
                                    .font(.headline)
                                Text("provider key: \(record.providerKeyId)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                Text("scopes: \(record.scopes.joined(separator: ", "))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                if let expires = record.expiresAt {
                                    Text("expires: \(expires)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                if record.revokedAt != nil {
                                    Text("已撤销")
                                        .font(.caption2)
                                        .foregroundStyle(.red)
                                }
                            }
                            Spacer()
                            if record.revokedAt == nil {
                                Button("撤销") {
                                    Task {
                                        do {
                                            try await vault.revokeOpenCodeCredential(record)
                                        } catch {
                                            statusMessage = error.localizedDescription
                                            statusIsError = true
                                        }
                                        revision += 1
                                    }
                                }
                                .tint(.red)
                            }
                        }
                    }
                }
                .listStyle(.inset)
                .frame(minHeight: 120)
            }
        }
        .sheet(item: $selectedIssuer, onDismiss: { revision += 1 }) { issuer in
            IssueOpenCodeKeyView(issuer: issuer)
                .environmentObject(vault)
        }
    }

    private func validationView(_ validation: OpenCodeValidation) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Workspace：\(validation.workspaceName)（\(validation.workspaceId)）")
            Text("Service Account：\(validation.serviceAccountName ?? "—")（\(validation.serviceAccountId ?? "—")）")
            Text("Key：\(validation.keyPrefix ?? validation.keyId)")
            Text("Role：\(validation.effectiveRole) · 权限：\(validation.permissions ?? "—")")
            Text("Scopes：\(validation.scopes.joined(separator: ", "))")
            if let expiresAt = validation.expiresAt {
                Text("到期：\(expiresAt)")
            }
        }
        .font(.caption.monospaced())
        .foregroundStyle(.secondary)
    }

    private func validateAndSave() {
        working = true
        statusMessage = nil
        validation = nil
        let key = managementKey
        let credentialLabel = label.trimmingCharacters(in: .whitespaces)
        Task {
            do {
                let result = try await OpenCodeAPIClient().validateManagementKey(key)
                guard result.canIssueKeys else {
                    throw OpenCodeAPIError.missingScope("keys:write")
                }
                let summary = """
                workspace=\(result.workspaceName) (\(result.workspaceId))
                service_account=\(result.serviceAccountName ?? "—") (\(result.serviceAccountId ?? "—"))
                role=\(result.effectiveRole)
                scopes=\(result.scopes.joined(separator: ","))
                expires_at=\(result.expiresAt ?? "never")
                """
                _ = try await vault.saveIssuerCredential(
                    platform: "OpenCode",
                    label: credentialLabel,
                    note: summary,
                    value: key)
                managementKey = ""
                validation = result
                statusMessage = "管理凭据已验证并加密保存"
                statusIsError = false
                revision += 1
            } catch {
                statusMessage = error.localizedDescription
                statusIsError = true
            }
            working = false
        }
    }
}


private struct IssueOpenCodeKeyView: View {
    let issuer: VaultItem
    @EnvironmentObject var vault: VaultModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var modelsRead = true
    @State private var modelsRequest = true
    @State private var usageRead = false
    @State private var expiryDays = 30
    @State private var selectedProfileId: String?
    @State private var env = "NBT_LLM_OPENCODE"
    @State private var working = false
    @State private var errorMessage: String?
    @State private var successMessage: String?

    private var scopes: [String] {
        var values: [String] = []
        if modelsRead { values.append("models:read") }
        if modelsRequest { values.append("models:request") }
        if usageRead { values.append("usage:read") }
        return values
    }

    private var canIssue: Bool {
        !working && !name.trimmingCharacters(in: .whitespaces).isEmpty &&
        !scopes.isEmpty &&
        (selectedProfileId == nil || !env.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("签发 OpenCode API Key")
                .font(.headline)
            Text("使用 \(issuer.label.isEmpty ? issuer.platform : issuer.label) 签发。Key 明文只写入 APIMan 加密保险箱，不会显示在界面。")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField("Key 名称，例如 NBT-Production", text: $name)
                .textFieldStyle(.roundedBorder)

            VStack(alignment: .leading, spacing: 4) {
                Toggle("Models: Read", isOn: $modelsRead)
                Toggle("Models: Request", isOn: $modelsRequest)
                Toggle("Usage: Read（可选）", isOn: $usageRead)
            }
            .toggleStyle(.checkbox)

            Picker("有效期", selection: $expiryDays) {
                Text("1 天").tag(1)
                Text("7 天").tag(7)
                Text("30 天").tag(30)
                Text("90 天").tag(90)
                Text("365 天").tag(365)
            }

            Picker("绑定 Profile", selection: $selectedProfileId) {
                Text("不绑定").tag(Optional<String>.none)
                ForEach(vault.broker.profiles) { profile in
                    Text(profile.name).tag(Optional(profile.id))
                }
            }

            if selectedProfileId != nil {
                TextField("环境变量名，例如 NBT_LLM_OPENCODE", text: $env)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if let successMessage {
                Text(successMessage)
                    .font(.caption)
                    .foregroundStyle(.green)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button(working ? "签发中…" : "Touch ID 签发") {
                    issue()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canIssue)
            }
        }
        .padding(16)
        .frame(width: 500)
    }

    private func issue() {
        working = true
        errorMessage = nil
        successMessage = nil
        let expiry = Calendar.current.date(byAdding: .day, value: expiryDays, to: Date()) ?? Date()
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        AppLog.info("requested OpenCode issue: issuer=\(issuer.id) scopes=\(scopes.joined(separator: ","))")
        Task {
            do {
                let result = try await vault.issueOpenCodeKey(
                    parentIssuer: issuer,
                    name: trimmedName,
                    scopes: scopes,
                    expiresAt: expiry,
                    profileId: selectedProfileId,
                    env: selectedProfileId == nil ? nil : env.trimmingCharacters(in: .whitespaces))
                var message = "已签发并保存：\(result.issued.providerKeyId)"
                if let bindingError = result.profileBindingError {
                    message += "；Profile 绑定失败：\(bindingError)"
                }
                successMessage = message
                errorMessage = nil
                AppLog.info("OpenCode issue succeeded: providerKey=\(result.issued.providerKeyId)")
            } catch {
                errorMessage = error.localizedDescription
                AppLog.error("OpenCode issue failed: \(error.localizedDescription)")
            }
            working = false
        }
    }
}
