import SwiftUI
import UniformTypeIdentifiers

/// Export sheet: wraps the vault key with a backup password and writes a
/// JSON backup file containing all (still-encrypted) entries.
struct ExportView: View {
    @EnvironmentObject var vault: VaultModel
    @Environment(\.dismiss) private var dismiss

    @State private var password = ""
    @State private var confirm = ""
    @State private var errorMessage: String?

    private var canExport: Bool {
        password.count >= 8 && password == confirm
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("导出备份")
                .font(.headline)
            Text("备份文件包含你的主密钥（用下面的导出密码加密）和全部条目，换设备时可用来恢复。请牢记导出密码。")
                .font(.caption)
                .foregroundStyle(.secondary)

            SecureField("导出密码（至少 8 位）", text: $password)
                .textFieldStyle(.roundedBorder)
            SecureField("确认导出密码", text: $confirm)
                .textFieldStyle(.roundedBorder)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("导出到文件…") { doExport() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canExport)
            }
        }
        .padding(16)
        .frame(width: 420)
        .onSubmit {
            if canExport { doExport() }
        }
    }

    private func doExport() {
        do {
            let data = try vault.buildExport(password: password)
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = "APIMan-vault-\(Self.dayStamp()).json"
            panel.canCreateDirectories = true
            if panel.runModal() == .OK, let url = panel.url {
                try data.write(to: url, options: .atomic)
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private static func dayStamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }
}

/// Import sheet: pick a backup file, enter its password, recover the vault
/// key into the Keychain, and upload any entries missing from the server.
struct ImportView: View {
    @EnvironmentObject var vault: VaultModel
    @Environment(\.dismiss) private var dismiss

    @State private var fileURL: URL?
    @State private var password = ""
    @State private var working = false
    @State private var errorMessage: String?

    private var canImport: Bool {
        fileURL != nil && !password.isEmpty && !working
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("从备份恢复")
                .font(.headline)
            Text("选择之前导出的备份文件，输入导出密码。它会把你的主密钥恢复进本机钥匙串，并把备份里服务器缺失的条目上传。")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Text(fileURL?.lastPathComponent ?? "未选择文件")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("选择文件…") { pickFile() }
            }

            SecureField("备份密码", text: $password)
                .textFieldStyle(.roundedBorder)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button(working ? "导入中…" : "导入") { doImport() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canImport)
            }
        }
        .padding(16)
        .frame(width: 420)
    }

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK {
            fileURL = panel.url
            errorMessage = nil
        }
    }

    private func doImport() {
        guard let fileURL else {
            errorMessage = "请先选择备份文件"
            return
        }
        working = true
        Task {
            do {
                let data = try Data(contentsOf: fileURL)
                let count = try await vault.importBackup(data: data, password: password)
                working = false
                if count == 0 {
                    errorMessage = "导入完成，服务器上已存在全部条目，未新增。"
                } else {
                    dismiss()
                }
            } catch {
                working = false
                errorMessage = error.localizedDescription
            }
        }
    }
}
