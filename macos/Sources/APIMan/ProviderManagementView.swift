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

            Text("当前原型只调用官方公开的 GET /api/v2/me 做权限校验，并保存管理凭据。创建/撤销子 Key 的 HTTP 契约尚未公开，因此不会猜测接口或自动签发。")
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
                            }
                            Spacer()
                            Button("删除", role: .destructive) {
                                Task {
                                    await vault.delete(item)
                                    revision += 1
                                }
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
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
