import SwiftUI

/// The conventional main window: a full management console. All APIMan
/// features live here — the menu bar popover is only a quick-copy shortcut
/// for the vault.
struct MainWindowView: View {
    @EnvironmentObject var vault: VaultModel

    var body: some View {
        VStack(spacing: 0) {
            TabView {
                KeyManagementTab()
                    .tabItem { Label("密钥", systemImage: "key") }
                ConnectionTab()
                    .tabItem { Label("连接", systemImage: "network") }
                BackupTab()
                    .tabItem { Label("备份", systemImage: "externaldrive") }
                LaunchProfilesTab()
                    .tabItem { Label("启动配置", systemImage: "square.stack.3d.up") }
                ProviderManagementTab()
                    .tabItem { Label("供应商管理", systemImage: "building.2.crop.circle") }
                AccessControlTab()
                    .tabItem { Label("访问控制", systemImage: "person.badge.key") }
            }
            .padding(16)

            Divider()

            HStack {
                Text("APIMan \(AppVersion.display)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                if let serverVersion = vault.serverVersion {
                    Text("· 服务器 v\(serverVersion)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("端到端加密")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
        .frame(minWidth: 620, minHeight: 470)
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

    @State private var syncPassword = ""
    @State private var syncWorking = false
    @State private var syncMessage: String?
    @State private var syncIsError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("连接与解锁")
                .font(.title2.weight(.semibold))

            connectionSection

            if vault.state == .needsSetup {
                serverSyncSection
                masterPasswordSection
            }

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
            Text("创建新保险箱")
                .font(.headline)
            Text("密码只在本机派生加密密钥，不会上传到服务器。若 NAS 上已有数据，请先用上方「从服务器同步」，否则新密钥无法解密旧条目。")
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

    private var serverSyncSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("已有保险箱？从服务器同步")
                .font(.headline)
            Text("输入之前设置的主密码（或同步密码），从 NAS 取回 vault key 并解锁。服务器只保存被密码包裹后的密钥。")
                .font(.caption)
                .foregroundStyle(.secondary)
            SecureField("主密码 / 同步密码", text: $syncPassword)
                .textFieldStyle(.roundedBorder)
            Button(syncWorking ? "同步中…" : "从服务器解锁") { syncFromServer() }
                .buttonStyle(.borderedProminent)
                .disabled(syncWorking || syncPassword.isEmpty)
            if let syncMessage {
                Text(syncMessage)
                    .font(.caption)
                    .foregroundStyle(syncIsError ? Color.red : .green)
            }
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

    @discardableResult
    private func applyConnectionFields() -> Bool {
        let trimmed = baseURL.trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else {
            showStatus("服务器地址不能为空", isError: true)
            return false
        }
        vault.serverConfig = ServerConfig(
            baseURL: trimmed,
            token: token.trimmingCharacters(in: .whitespaces))
        return true
    }

    private func syncFromServer() {
        let trimmed = baseURL.trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else {
            syncMessage = "服务器地址不能为空"
            syncIsError = true
            return
        }
        guard !token.trimmingCharacters(in: .whitespaces).isEmpty else {
            syncMessage = "请填写 API Token"
            syncIsError = true
            return
        }
        vault.serverConfig = ServerConfig(
            baseURL: trimmed,
            token: token.trimmingCharacters(in: .whitespaces))
        syncWorking = true
        syncMessage = "正在从服务器同步…"
        syncIsError = false
        Task { @MainActor in
            do {
                try await vault.unlockFromServer(password: syncPassword)
                syncWorking = false
                syncMessage = "已从服务器同步并解锁 ✓"
                syncIsError = false
            } catch {
                syncWorking = false
                syncMessage = error.localizedDescription
                syncIsError = true
            }
        }
    }

    private func connect() {
        guard applyConnectionFields() else { return }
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

    @State private var syncPassword = ""
    @State private var syncConfirm = ""
    @State private var syncWorking = false
    @State private var syncMessage: String?
    @State private var syncIsError = false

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

            Divider()

            syncSection

            Spacer()
        }
        .sheet(isPresented: $showExport) { ExportView() }
        .sheet(isPresented: $showImport) { ImportView() }
    }

    private var syncSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("跨平台同步")
                .font(.headline)
            Text("把 vault key 用主密码包裹后保存到服务器。之后 Web / Windows 只需 Token + 同一密码即可解锁，无需导出备份文件。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("忘记原主密码也没关系：这里可以设置一个新的同步密码，它只用于包裹现有 vault key，不会改变已存的密文。")
                .font(.caption2)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                SecureField("主密码 / 同步密码（至少 8 位）", text: $syncPassword)
                    .textFieldStyle(.roundedBorder)
                SecureField("确认密码", text: $syncConfirm)
                    .textFieldStyle(.roundedBorder)
            }
            Button(syncWorking ? "上传中…" : "启用 / 更新同步密码") { enableSync() }
                .buttonStyle(.borderedProminent)
                .disabled(syncWorking || syncPassword.isEmpty || syncConfirm.isEmpty || vault.state != .unlocked)
            if let syncMessage {
                Text(syncMessage)
                    .font(.caption)
                    .foregroundStyle(syncIsError ? Color.red : .green)
            }
        }
    }

    private func enableSync() {
        guard syncPassword.count >= 8 else {
            syncMessage = "密码至少 8 位"
            syncIsError = true
            return
        }
        guard syncPassword == syncConfirm else {
            syncMessage = "两次输入的密码不一致"
            syncIsError = true
            return
        }
        syncWorking = true
        syncMessage = "正在上传同步密钥…"
        syncIsError = false
        let password = syncPassword
        Task { @MainActor in
            do {
                try await vault.enableSync(password: password)
                syncWorking = false
                syncPassword = ""
                syncConfirm = ""
                syncMessage = "已启用跨平台同步 ✓"
                syncIsError = false
            } catch {
                syncWorking = false
                syncMessage = error.localizedDescription
                syncIsError = true
            }
        }
    }
}
