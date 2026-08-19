import SwiftUI

/// Settings sheet: server address, API token, clipboard restore behavior,
/// and backup export/import.
struct SettingsView: View {
    @EnvironmentObject var vault: VaultModel
    @Environment(\.dismiss) private var dismiss

    @State private var baseURL = ""
    @State private var token = ""
    @State private var showExport = false
    @State private var showImport = false
    @State private var saving = false
    @State private var statusMessage: String?
    @State private var statusIsError = false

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

            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(statusIsError ? Color.red : .green)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button(saving ? "保存中…" : "保存并刷新") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(saving)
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

    private func save() {
        let trimmedBase = baseURL.trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmedBase.isEmpty else {
            statusMessage = "服务器地址不能为空"
            statusIsError = true
            return
        }
        // Persist immediately (didSet writes to UserDefaults), then verify.
        vault.serverConfig = ServerConfig(
            baseURL: trimmedBase,
            token: token.trimmingCharacters(in: .whitespaces))
        saving = true
        statusMessage = "正在保存并刷新…"
        statusIsError = false

        Task { @MainActor in
            vault.state = .unlocked
            await vault.refresh()
            saving = false
            if case .error(let message) = vault.state {
                statusMessage = "已保存，但连接失败：\(message)"
                statusIsError = true
            } else {
                statusMessage = "已保存 ✓ 连接正常"
                statusIsError = false
                try? await Task.sleep(nanoseconds: 800_000_000)
                dismiss()
            }
        }
    }
}
