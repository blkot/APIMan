import SwiftUI

/// The conventional settings window: server connection, master password
/// setup/unlock, backup export/import, and clipboard behavior. Opened from
/// the menu bar until the vault is connected & unlocked.
struct MainWindowView: View {
    @EnvironmentObject var vault: VaultModel

    @State private var baseURL = ""
    @State private var token = ""
    @State private var password = ""
    @State private var confirm = ""
    @State private var working = false
    @State private var statusMessage: String?
    @State private var statusIsError = false
    @State private var showExport = false
    @State private var showImport = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header

                if vault.state == .needsSetup {
                    masterPasswordSection
                }

                connectionSection

                if vault.state == .unlocked {
                    unlockedBadge
                }

                backupSection
                miscSection
            }
            .padding(20)
        }
        .frame(minWidth: 420, minHeight: 500)
        .onAppear {
            baseURL = vault.serverConfig.baseURL
            token = vault.serverConfig.token
        }
        .sheet(isPresented: $showExport) { ExportView() }
        .sheet(isPresented: $showImport) { ImportView() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "key.fill")
                .font(.system(size: 24))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("APIMan").font(.title2.weight(.semibold))
                Text("连接并解锁后，菜单栏即可取用你的 API Key")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var masterPasswordSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("主密码（首次使用）")
                .font(.headline)
            Text("密码只在本机派生加密密钥，不会上传到服务器")
                .font(.caption)
                .foregroundStyle(.secondary)
            SecureField("主密码（至少 8 位）", text: $password)
                .textFieldStyle(.roundedBorder)
            SecureField("确认主密码", text: $confirm)
                .textFieldStyle(.roundedBorder)
            Button("设置主密码") { setupMasterPassword() }
                .buttonStyle(.borderedProminent)
                .disabled(password.isEmpty || confirm.isEmpty)
            Text("设置后，再在下方填写服务器并点击「保存并连接」。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var connectionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("服务器连接")
                .font(.headline)
            Text("你的 NAS 上部署的后端地址和 API Token")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("http://192.168.1.10:8080", text: $baseURL)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
            SecureField("API Token", text: $token)
                .textFieldStyle(.roundedBorder)
            Button(working ? "连接中…" : "保存并连接") { connect() }
                .buttonStyle(.borderedProminent)
                .disabled(working || baseURL.trimmingCharacters(in: .whitespaces).isEmpty)

            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(statusIsError ? Color.red : .green)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var unlockedBadge: some View {
        Label("已连接并解锁 ✓ 可以关闭本窗口，在菜单栏取用 key", systemImage: "lock.open")
            .font(.caption)
            .foregroundStyle(.green)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var backupSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("备份")
                .font(.headline)
            HStack(spacing: 8) {
                Button("导出备份…") { showExport = true }
                Button("从备份恢复…") { showImport = true }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var miscSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("通用")
                .font(.headline)
            Toggle("复制后 20 秒自动还原剪贴板", isOn: $vault.restoreClipboard)
                .onChange(of: vault.restoreClipboard) { _ in
                    vault.persistClipboardPreference()
                }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }

    // MARK: - Actions

    private func setupMasterPassword() {
        guard password.count >= 8 else {
            showStatus("密码至少 8 位", isError: true)
            return
        }
        guard password == confirm else {
            showStatus("两次输入不一致", isError: true)
            return
        }
        do {
            try vault.setup(masterPassword: password)
            showStatus("主密码已设置 ✓", isError: false)
        } catch {
            showStatus(error.localizedDescription, isError: true)
        }
    }

    private func connect() {
        let trimmed = baseURL.trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else {
            showStatus("服务器地址不能为空", isError: true)
            return
        }
        // Persist immediately, then verify in the background.
        vault.serverConfig = ServerConfig(
            baseURL: trimmed,
            token: token.trimmingCharacters(in: .whitespaces))
        working = true
        showStatus("正在连接…", isError: false)

        Task { @MainActor in
            vault.state = .unlocked
            await vault.refresh()
            working = false
            switch vault.state {
            case .unlocked:
                showStatus("已连接并解锁 ✓ 可以关闭本窗口", isError: false)
            case .needsSetup:
                showStatus("请先在上方设置主密码", isError: true)
            case .error(let message):
                showStatus("连接失败：\(message)", isError: true)
            case .loading:
                break
            }
        }
    }

    private func showStatus(_ message: String, isError: Bool) {
        statusMessage = message
        statusIsError = isError
    }
}
