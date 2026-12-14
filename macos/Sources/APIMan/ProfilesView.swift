import APIManCore
import SwiftUI

struct LaunchProfilesTab: View {
    @EnvironmentObject var vault: VaultModel
    @State private var revision = 0
    @State private var editing: SecretProfile?
    @State private var showEditor = false
    @State private var confirmDelete: SecretProfile?

    private var profiles: [SecretProfile] {
        _ = revision
        return vault.broker.profiles
    }

    private var secretItems: [VaultItem] {
        vault.items.filter { $0.kind == .secret }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("启动配置")
                        .font(.title2.weight(.semibold))
                    Text("一次授权多个 key，并交给 apiman exec --profile 注入子进程")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    editing = nil
                    showEditor = true
                } label: {
                    Label("新建 Profile", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .disabled(secretItems.isEmpty)
            }

            Text("Profile 只保存 vault 条目 ID 和环境变量名，不保存 key 明文。执行时仍需 Touch ID / macOS 密码；一次确认会覆盖该 Profile 中所有 required/optional 绑定。")
                .font(.caption)
                .foregroundStyle(.secondary)

            if profiles.isEmpty {
                Spacer()
                Label("还没有启动配置", systemImage: "square.stack.3d.up.slash")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Text("先添加 API Key，再创建一个 Profile，例如 nbt。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                List {
                    ForEach(profiles) { profile in
                        profileRow(profile)
                    }
                }
                .listStyle(.inset)
            }
        }
        .sheet(isPresented: $showEditor) {
            ProfileEditorView(profile: editing)
                .environmentObject(vault)
        }
        .alert("删除启动配置？", isPresented: Binding(
            get: { confirmDelete != nil },
            set: { if !$0 { confirmDelete = nil } })) {
            Button("删除", role: .destructive) {
                if let profile = confirmDelete {
                    vault.broker.deleteProfile(id: profile.id)
                    revision += 1
                }
                confirmDelete = nil
            }
            Button("取消", role: .cancel) { confirmDelete = nil }
        } message: {
            Text("删除后，使用该 Profile 的 apiman exec 命令将无法执行。")
        }
    }

    private func profileRow(_ profile: SecretProfile) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(profile.name)
                        .font(.headline)
                    Text("\(profile.bindings.count) 个环境变量")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("编辑") {
                    editing = profile
                    showEditor = true
                }
                Button("删除", role: .destructive) {
                    confirmDelete = profile
                }
            }

            ForEach(profile.bindings) { binding in
                HStack(spacing: 8) {
                    Text(binding.env)
                        .font(.caption.monospaced())
                    Text("←")
                        .foregroundStyle(.secondary)
                    Text(itemTitle(binding.entryId))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Text(binding.required ? "required" : "optional")
                        .font(.caption2)
                        .foregroundStyle(binding.required ? .primary : .secondary)
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func itemTitle(_ id: String) -> String {
        guard let item = vault.items.first(where: { $0.id == id }) else {
            return "条目已删除：\(id)"
        }
        return item.label.isEmpty ? item.platform : "\(item.platform) / \(item.label)"
    }
}

private struct ProfileDraftBinding: Identifiable {
    let id = UUID()
    var entryId: String
    var env: String
    var required: Bool

    init(entryId: String = "", env: String = "", required: Bool = true) {
        self.entryId = entryId
        self.env = env
        self.required = required
    }

    init(_ binding: ProfileBinding) {
        self.entryId = binding.entryId
        self.env = binding.env
        self.required = binding.required
    }
}

private struct ProfileEditorView: View {
    let profile: SecretProfile?
    @EnvironmentObject var vault: VaultModel
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var bindings: [ProfileDraftBinding]
    @State private var errorMessage: String?
    @State private var saving = false

    init(profile: SecretProfile?) {
        self.profile = profile
        _name = State(initialValue: profile?.name ?? "")
        _bindings = State(initialValue: profile?.bindings.map(ProfileDraftBinding.init) ?? [])
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty &&
        !bindings.isEmpty &&
        !saving
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(profile == nil ? "新建启动配置" : "编辑启动配置")
                .font(.headline)

            TextField("Profile 名称，例如 nbt", text: $name)
                .textFieldStyle(.roundedBorder)

            ForEach($bindings) { $binding in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Picker("Key", selection: $binding.entryId) {
                            ForEach(vault.items.filter { $0.kind == .secret }) { item in
                                Text(item.label.isEmpty
                                     ? item.platform
                                     : "\(item.platform) / \(item.label)")
                                    .tag(item.id)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity)

                        Toggle("required", isOn: $binding.required)
                            .toggleStyle(.checkbox)

                        Button {
                            bindings.removeAll { $0.id == binding.id }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.red)
                    }

                    TextField("环境变量名，如 NBT_LLM_OPENAI", text: $binding.env)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8)
                    .fill(Color(nsColor: .controlBackgroundColor)))
            }

            Button {
                let first = vault.items.first(where: { $0.kind == .secret })?.id ?? ""
                bindings.append(ProfileDraftBinding(entryId: first))
            } label: {
                Label("添加 key 绑定", systemImage: "plus")
            }
            .disabled(vault.items.filter { $0.kind == .secret }.isEmpty)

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
        .frame(width: 560)
    }

    private func save() {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        let converted = bindings.map {
            ProfileBinding(entryId: $0.entryId, env: $0.env, required: $0.required)
        }
        let candidate = SecretProfile(
            id: profile?.id ?? UUID().uuidString,
            name: trimmedName,
            bindings: converted,
            createdAt: profile?.createdAt ?? ISO8601DateFormatter().string(from: Date()))
        do {
            try ProfileValidation.validate(candidate)
            saving = true
            try vault.broker.saveProfile(candidate)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            saving = false
        }
    }
}
