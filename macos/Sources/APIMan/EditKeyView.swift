import SwiftUI

/// Sheet for editing an existing key. Fields are prefilled from the decrypted
/// item; saving re-encrypts locally and PUTs the full record.
struct EditKeyView: View {
    let item: VaultItem
    @EnvironmentObject var vault: VaultModel
    @Environment(\.dismiss) private var dismiss

    // Built-in providers + platforms already saved in the vault + Custom.
    private var choices: [String] {
        var names = PlatformProvider.common
        for platform in vault.items.map(\.platform) where !names.contains(platform) {
            names.append(platform)
        }
        names.append(PlatformProvider.custom)
        return names
    }
    @State private var selection: String
    @State private var customName: String
    @State private var key: String
    @State private var label: String
    @State private var note: String
    @State private var saving = false
    @State private var errorMessage: String?

    init(item: VaultItem) {
        self.item = item
        let isCommon = PlatformProvider.common.contains(item.platform)
        _selection = State(initialValue: isCommon ? item.platform : PlatformProvider.custom)
        _customName = State(initialValue: isCommon ? "" : item.platform)
        _key = State(initialValue: item.plaintext ?? "")
        _label = State(initialValue: item.label)
        _note = State(initialValue: item.note)
    }

    private var platformName: String {
        selection == PlatformProvider.custom
            ? customName.trimmingCharacters(in: .whitespaces)
            : selection
    }

    private var canSave: Bool {
        !platformName.isEmpty && !key.isEmpty && !saving
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("编辑 Key")
                .font(.headline)
            Text(item.platform)
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("平台", selection: $selection) {
                ForEach(choices, id: \.self) { name in
                    Text(name).tag(name)
                }
            }

            if selection == PlatformProvider.custom {
                TextField("自定义名称", text: $customName)
                    .textFieldStyle(.roundedBorder)
            }

            SecureField("API Key", text: $key)
                .textFieldStyle(.roundedBorder)

            TextField("环境备注（可选）", text: $label)
                .textFieldStyle(.roundedBorder)

            SecureField("提示备注（可选）", text: $note)
                .textFieldStyle(.roundedBorder)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
            }
        }
        .padding(16)
        .frame(width: 380)
    }

    private func save() {
        saving = true
        Task {
            do {
                try await vault.update(
                    item,
                    platform: platformName,
                    label: label,
                    key: key,
                    note: note)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                saving = false
            }
        }
    }
}
