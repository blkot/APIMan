import SwiftUI

/// Settings sheet: server address, API token, clipboard restore behavior,
/// and backup export/import.
struct SettingsView: View {
    @EnvironmentObject var vault: VaultModel
    @Environment(\.dismiss) private var dismiss

    @State private var baseURL = ""
    @State private var token = ""
    @State private var saved = false
    @State private var showExport = false
    @State private var showImport = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("设置")
                .font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                Text("服务器地址").font(.caption)
                TextField("http://192.168.1.10:8080", text: $baseURL)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("API Token").font(.caption)
                SecureField("部署时生成的 API_TOKEN", text: $token)
                    .textFieldStyle(.roundedBorder)
            }

            Toggle("复制后 20 秒自动还原剪贴板", isOn: $vault.restoreClipboard)
                .onChange(of: vault.restoreClipboard) { _ in
                    vault.persistClipboardPreference()
                }

            Divider()

            HStack(spacing: 8) {
                Button("导出备份…") { showExport = true }
                Button("从备份恢复…") { showImport = true }
            }

            if saved {
                Text("已保存")
                    .font(.caption)
                    .foregroundStyle(.green)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存并刷新") {
                    vault.serverConfig = ServerConfig(
                        baseURL: baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
                        token: token.trimmingCharacters(in: .whitespaces))
                    saved = true
                    Task {
                        vault.state = .unlocked
                        await vault.refresh()
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 380)
        .onAppear {
            baseURL = vault.serverConfig.baseURL
            token = vault.serverConfig.token
        }
        .sheet(isPresented: $showExport) { ExportView() }
        .sheet(isPresented: $showImport) { ImportView() }
    }
}
