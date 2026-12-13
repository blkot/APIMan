import APIManCore
import SwiftUI

struct AccessControlTab: View {
    @EnvironmentObject var vault: VaultModel
    @State private var revision = 0

    private var clients: [ClientSummary] {
        _ = revision
        return vault.broker.clientSummaries
    }

    private var events: [AuditEvent] {
        _ = revision
        return vault.broker.recentAuditEvents
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("第三方应用访问控制")
                        .font(.title2.weight(.semibold))
                    Text(vault.broker.brokerStatusText)
                        .font(.caption)
                        .foregroundStyle(vault.broker.isRunning ? .green : .secondary)
                }
                Spacer()
                Button {
                    revision += 1
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
            }

            Text("第三方应用只能通过本机 Broker 申请 key。首次只读访问需要用户确认；管理权限需在这里显式开启。每次读取、修改或删除仍会触发 Touch ID 或 macOS 密码。")
                .font(.caption)
                .foregroundStyle(.secondary)

            if clients.isEmpty {
                Spacer()
                Label("还没有第三方应用请求过访问", systemImage: "person.badge.key")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Text("让应用或 CLI 连接 APIMan 本地 Broker 后，会在这里看到授权记录。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                List {
                    Section("已授权应用") {
                        ForEach(clients) { client in
                            clientRow(client)
                        }
                    }
                }
                .listStyle(.inset)
            }

            Divider()

            Text("最近审计")
                .font(.headline)
            if events.isEmpty {
                Text("暂无访问记录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                List(events.prefix(50)) { event in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: event.result == "allowed" ? "checkmark.circle" : "xmark.circle")
                            .foregroundStyle(event.result == "allowed" ? .green : .red)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(event.clientName) · \(event.action)")
                                .font(.caption.weight(.medium))
                            Text(event.profile ?? [event.platform, event.label].compactMap { $0 }.joined(separator: " / "))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(event.timestamp)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                .listStyle(.inset)
                .frame(minHeight: 140)
            }
        }
    }

    private func clientRow(_ client: ClientSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(client.name)
                        .font(.headline)
                    Text(client.bundleId.isEmpty ? client.id : client.bundleId)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !client.teamId.isEmpty {
                        Text("Team ID: \(client.teamId)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("撤销", role: .destructive) {
                    vault.broker.revokeClient(clientId: client.id)
                    revision += 1
                }
                .disabled(client.revoked)
            }

            HStack(spacing: 14) {
                scopeToggle(client, scope: .metadataRead, label: "元数据")
                scopeToggle(client, scope: .secretRead, label: "读取")
                scopeToggle(client, scope: .profileExec, label: "启动配置")
                scopeToggle(client, scope: .secretWrite, label: "写入")
                scopeToggle(client, scope: .secretDelete, label: "删除")
                scopeToggle(client, scope: .clientAdmin, label: "管理授权")
            }
            .font(.caption)

            if client.revoked {
                Text("授权已撤销")
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
    }

    private func scopeToggle(_ client: ClientSummary, scope: BrokerScope, label: String) -> some View {
        Toggle(label, isOn: Binding(
            get: { client.scopes.contains(scope) },
            set: { enabled in
                var scopes = client.scopes
                if enabled {
                    if !scopes.contains(scope) { scopes.append(scope) }
                } else {
                    scopes.removeAll { $0 == scope }
                }
                vault.broker.updateScopes(clientId: client.id, scopes: scopes)
                revision += 1
            }))
            .toggleStyle(.checkbox)
    }
}
