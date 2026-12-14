import AppKit
import SwiftUI

/// Main menu bar popover. When connected & unlocked it shows the key list;
/// otherwise a short prompt pointing at the main window for setup/connection.
struct MenuBarView: View {
    @EnvironmentObject var vault: VaultModel
    @Environment(\.openWindow) private var openWindow
    @State private var showAdd = false
    @State private var editingItem: VaultItem?

    var body: some View {
        VStack(spacing: 0) {
            switch vault.state {
            case .loading:
                ProgressView().padding()
            case .needsSetup, .error:
                ConnectPromptView {
                    openWindow(id: "main")
                }
            case .unlocked:
                content
            }
        }
        .frame(width: 360)
        .sheet(isPresented: $showAdd) { AddKeyView() }
        .sheet(item: $editingItem) { item in EditKeyView(item: item) }
        // Right-click on empty popover background: settings / quit.
        .contextMenu {
            Button("打开设置…") { openWindow(id: "main") }
            Divider()
            Button("退出 APIMan") { NSApplication.shared.terminate(nil) }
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
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(VaultModel.groups(from: vault.filteredItems)) { group in
                            HStack(spacing: 4) {
                                PlatformIcon(platform: group.platform, size: 13)
                                Text(group.platform)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.top, 6)
                            ForEach(group.items) { item in
                                KeyRow(item: item) { editingItem = $0 }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Divider()

            HStack {
                Button {
                    openWindow(id: "main")
                } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.borderless)
                .help("设置")

                Spacer()

                Text(vault.filteredItems.count == 1 ? "1 个 key" : "\(vault.filteredItems.count) 个 key")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text("v\(AppVersion.short)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)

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

/// Shown in the popover before the vault is connected & unlocked.
struct ConnectPromptView: View {
    let openWindow: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "key.slash")
                .font(.system(size: 26))
                .foregroundStyle(.secondary)
            Text("尚未完成连接与解锁")
                .font(.headline)
            Text("请在主窗口配置服务器地址、Token，并设置/解锁主密码")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("打开主窗口") { openWindow() }
                .buttonStyle(.borderedProminent)
        }
        .padding(20)
    }
}

/// One row: platform name + masked key + reveal/copy buttons.
struct KeyRow: View {
    let item: VaultItem
    var onEdit: (VaultItem) -> Void = { _ in }
    @EnvironmentObject var vault: VaultModel
    @State private var revealedValue: String?
    @State private var decryptFailed = false
    @State private var loading = false

    var body: some View {
        HStack(spacing: 8) {
            PlatformIcon(platform: item.platform, size: 18)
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

            Text(revealedValue ?? (decryptFailed ? "解密失败" : VaultModel.masked(nil)))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Button {
                Task { await toggleReveal() }
            } label: {
                Image(systemName: revealedValue == nil ? "eye" : "eye.slash")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .disabled(loading)
            .help(revealedValue == nil ? "显示明文（需要 Touch ID / 密码）" : "隐藏明文")

            Button {
                Task { await vault.copy(item) }
            } label: {
                Image(systemName: vault.copiedID == item.id ? "checkmark.circle.fill" : "doc.on.doc")
                    .foregroundStyle(vault.copiedID == item.id ? .green : .secondary)
            }
            .buttonStyle(.borderless)
            .help("复制（需要 Touch ID / 密码）")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .contextMenu {
            Button("复制") { Task { await vault.copy(item) } }
            Button("编辑…") { Task { await openEditor() } }
            Divider()
            Button("删除", role: .destructive) {
                Task { await vault.delete(item) }
            }
        }
    }

    private func toggleReveal() async {
        if revealedValue != nil {
            revealedValue = nil
            return
        }
        loading = true
        defer { loading = false }
        do {
            revealedValue = try await vault.decrypt(item)
            decryptFailed = false
        } catch {
            decryptFailed = true
        }
    }

    private func openEditor() async {
        loading = true
        defer { loading = false }
        do {
            onEdit(try await vault.loadedItem(item))
        } catch {
            decryptFailed = true
        }
    }
}
