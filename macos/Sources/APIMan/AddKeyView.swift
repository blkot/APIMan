import SwiftUI

/// Sheet for adding a new key. Choose a platform from the curated list (or
/// "Custom" for an arbitrary name), paste the key, encrypt locally, save.
struct AddKeyView: View {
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
    @State private var selection = "OpenAI"
    @State private var customName = ""
    @State private var key = ""
    @State private var label = ""
    @State private var note = ""
    @State private var saving = false
    @State private var errorMessage: String?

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
            Text("添加 API Key")
                .font(.headline)

            Picker("平台", selection: $selection) {
                ForEach(choices, id: \.self) { name in
                    Text(name).tag(name)
                }
            }

            if selection == PlatformProvider.custom {
                TextField("自定义名称（如：我的私有服务）", text: $customName)
                    .textFieldStyle(.roundedBorder)
            }

            SecureField("API Key（明文粘贴，本地加密后保存）", text: $key)
                .textFieldStyle(.roundedBorder)

            TextField("环境备注（可选，如：生产环境）", text: $label)
                .textFieldStyle(.roundedBorder)

            SecureField("提示备注（可选，明文保存，勿放机密）", text: $note)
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
                try await vault.saveNew(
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
