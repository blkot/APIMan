import AppKit
import SwiftUI

/// Main menu bar popover content: search + list of keys + add / settings.
struct MenuBarView: View {
    @EnvironmentObject var vault: VaultModel
    @EnvironmentObject var comms: AppComms
    @State private var showAdd = false
    @State private var showSettings = false
    @State private var editingItem: VaultItem?

    var body: some View {
        VStack(spacing: 0) {
            switch vault.state {
            case .loading:
                ProgressView().padding()
            case .needsSetup:
                SetupView()
            case .error(let message):
                ErrorView(message: message, showSettings: $showSettings)
            case .unlocked:
                content
            }
        }
        .frame(width: 360)
        .sheet(isPresented: $showAdd) { AddKeyView() }
        .sheet(item: $editingItem) { item in EditKeyView(item: item) }
        .sheet(isPresented: $showSettings) { SettingsView() }
        // Right-click on empty popover background: settings / quit.
        .contextMenu {
            Button("设置…") { showSettings = true }
            Divider()
            Button("退出 APIMan") { NSApplication.shared.terminate(nil) }
        }
        // Bridge: the menu bar icon's native right-click menu lives outside
        // this view tree and requests settings through AppComms; mirror that
        // into the local @State that actually drives the sheet.
        .onChange(of: comms.showSettings) { requested in
            if requested {
                showSettings = true
                comms.showSettings = false
            }
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索平台 / 名称…", text: $vault.searchText)
                    .textFieldStyle(.plain)
                Button {
                    showAdd = true
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .help("添加新的 API Key")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Divider()

            if vault.filteredItems.isEmpty {
                VStack(spacing: 4) {
                    Image(systemName: "key.slash")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("还没有可用的 key\n点右上角 + 添加第一个")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(vault.filteredItems) { item in
                            KeyRow(item: item) { editingItem = $0 }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Divider()

            HStack {
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.borderless)
                .help("设置")

                Spacer()

                Text(vault.items.count == 1 ? "1 个 key" : "\(vault.items.count) 个 key")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button("刷新") {
                    Task { await vault.refresh() }
                }
                .buttonStyle(.borderless)
                .font(.caption)

                Button {
                    NSApplication.shared.terminate(nil)
                } label: {
                    Image(systemName: "power")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("退出 APIMan (⌘Q)")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
    }
}

/// One row: platform name + masked key + reveal/copy buttons.
struct KeyRow: View {
    let item: VaultItem
    var onEdit: (VaultItem) -> Void = { _ in }
    @EnvironmentObject var vault: VaultModel
    @State private var reveal = false

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.platform)
                    .font(.system(size: 13, weight: .medium))
                if !item.label.isEmpty {
                    Text(item.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(reveal ? (item.plaintext ?? "解密失败") : VaultModel.masked(item.plaintext))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Button {
                reveal.toggle()
            } label: {
                Image(systemName: reveal ? "eye.slash" : "eye")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help(reveal ? "隐藏明文" : "显示明文")

            Button {
                vault.copy(item)
            } label: {
                Image(systemName: vault.copiedID == item.id ? "checkmark.circle.fill" : "doc.on.doc")
                    .foregroundStyle(vault.copiedID == item.id ? .green : .secondary)
            }
            .buttonStyle(.borderless)
            .help("复制")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .contextMenu {
            Button("复制") { vault.copy(item) }
            Button("编辑…") { onEdit(item) }
            Divider()
            Button("删除", role: .destructive) {
                Task { await vault.delete(item) }
            }
        }
    }
}

/// First-run view: set up the master password that derives the vault key.
struct SetupView: View {
    @EnvironmentObject var vault: VaultModel
    @State private var password = ""
    @State private var confirm = ""
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "key.fill")
                .font(.system(size: 34))
                .foregroundStyle(.tint)
            Text("首次使用，设置主密码")
                .font(.headline)
            Text("密码仅用于在本机生成你的加密密钥，不会上传")
                .font(.caption)
                .foregroundStyle(.secondary)

            SecureField("主密码（至少 8 位）", text: $password)
                .textFieldStyle(.roundedBorder)
            SecureField("再次输入确认", text: $confirm)
                .textFieldStyle(.roundedBorder)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Button("开始使用") {
                activate()
            }
            .buttonStyle(.borderedProminent)
            .disabled(password.isEmpty || confirm.isEmpty)
        }
        .padding(16)
    }

    private func activate() {
        guard password.count >= 8 else {
            errorMessage = "密码至少 8 位"
            return
        }
        guard password == confirm else {
            errorMessage = "两次输入不一致"
            return
        }
        do {
            try vault.setup(masterPassword: password)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Error view shown when the server can't be reached / auth fails.
struct ErrorView: View {
    let message: String
    @Binding var showSettings: Bool
    @EnvironmentObject var vault: VaultModel

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 28))
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .multilineTextAlignment(.center)
            HStack {
                Button("去设置") { showSettings = true }
                Button("重试") {
                    vault.state = .unlocked
                    Task { await vault.refresh() }
                }
            }
            .controlSize(.small)
        }
        .padding(16)
    }
}
