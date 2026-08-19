import SwiftUI

/// The conventional main window: a full management console. All APIMan
/// features live here — the menu bar popover is only a quick-copy shortcut
/// for the vault.
struct MainWindowView: View {
    var body: some View {
        TabView {
            KeyManagementTab()
                .tabItem { Label("密钥", systemImage: "key") }
            ConnectionTab()
                .tabItem { Label("连接", systemImage: "network") }
            BackupTab()
                .tabItem { Label("备份", systemImage: "externaldrive") }
        }
        .padding(16)
        .frame(minWidth: 620, minHeight: 440)
    }
}

// MARK: - Keys

struct KeyManagementTab: View {
    @EnvironmentObject var vault: VaultModel
    @State private var showAdd = false
    @State private var editingItem: VaultItem?
    @State private var showImport = false
    @State private var confirmDeleteUndecryptable = false

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("API Key 管理")
                    .font(.title2.weight(.semibold))
                Spacer()
                Button {
                    Task { await vault.refresh() }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                Button {
                    showAdd = true
                } label: {
                    Label("添加 key", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }

            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索平台 / 名称…", text: $vault.searchText)
                    .textFieldStyle(.roundedBorder)
            }

            switch vault.state {
            case .loading:
                Spacer()
                ProgressView()
                Spacer()
            case .needsSetup, .error:
                Spacer()
                Label("请先完成连接与解锁", systemImage: "lock")
                    .font(.headline)
                Text("切换到「连接」标签页，配置服务器地址、Token 并设置主密码")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            case .unlocked:
                if vault.undecryptableCount > 0 {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(
                            "\(vault.undecryptableCount) 个条目无法用当前主密码解密（主密钥不匹配）",
                            systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text("如果你有备份文件，先「从备份恢复」找回正确的主密钥；没有备份则这些条目已不可读，只能删除后重新添加。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Button("从备份恢复…") { showImport = true }
                            Button("删除无法解密的条目") { confirmDeleteUndecryptable = true }
                                .tint(.red)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
                }
                if vault.filteredItems.isEmpty {
                    Spacer()
                    Label("还没有 key", systemImage: "key.slash")
                        .font(.headline)
                    Text("点右上角「添加 key」保存第一个，或搜索别的名称")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                } else {
                    List {
                        ForEach(VaultModel.groups(from: vault.filteredItems)) { group in
                            Section {
                                ForEach(group.items) { item in
                                    KeyRow(item: item) { editingItem = $0 }
                                }
                            } header: {
                                HStack(spacing: 4) {
                                    PlatformIcon(platform: group.platform, size: 14)
                                    Text(group.platform)
                                }
                            }
                        }
                    }
                    .listStyle(.inset)
                }
            }
        }
        .sheet(isPresented: $showAdd) { AddKeyView() }
        .sheet(item: $editingItem) { item in EditKeyView(item: item) }
        .sheet(isPresented: $showImport) { ImportView() }
        .alert("删除无法解密的条目？", isPresented: $confirmDeleteUndecryptable) {
            Button("删除 \(vault.undecryptableCount) 条", role: .destructive) {
                Task { _ = await vault.deleteUndecryptable() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("这些条目无法用当前主密钥解密，删除后无法恢复。")
        }
    }
}

// MARK: - Connection

struct ConnectionTab: View {
    @EnvironmentObject var vault: VaultModel

    @State private var baseURL = ""
    @State private var token = ""
    @State private var password = ""
    @State private var confirm = ""
    @State private var working = false
    @State private var statusMessage: String?
    @State private var statusIsError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("连接与解锁")
                .font(.title2.weight(.semibold))

            if vault.state == .needsSetup {
                masterPasswordSection
            }

            connectionSection

            if vault.state == .unlocked {
                Label("已连接并解锁 ✓ 可以开始使用", systemImage: "lock.open")
                    .font(.caption)
                    .foregroundStyle(.green)
            }

            Spacer()
        }
        .onAppear {
            baseURL = vault.serverConfig.baseURL
            token = vault.serverConfig.token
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
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var connectionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("服务器连接")
                .font(.headline)
            Text("你 NAS 上后端服务的地址和 API Token")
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
                showStatus("已连接并解锁 ✓ 可以开始使用", isError: false)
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

// MARK: - Backup

struct BackupTab: View {
    @EnvironmentObject var vault: VaultModel
    @State private var showExport = false
    @State private var showImport = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("备份与通用")
                .font(.title2.weight(.semibold))
            Text("备份文件用导出密码加密（PBKDF2 + AES-GCM 保护你的主密钥），换设备时用它恢复。")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button("导出备份…") { showExport = true }
                Button("从备份恢复…") { showImport = true }
            }

            Divider()
                .padding(.vertical, 4)

            Toggle("复制后 20 秒自动还原剪贴板", isOn: $vault.restoreClipboard)
                .onChange(of: vault.restoreClipboard) { _ in
                    vault.persistClipboardPreference()
                }

            Spacer()
        }
        .sheet(isPresented: $showExport) { ExportView() }
        .sheet(isPresented: $showImport) { ImportView() }
    }
}
