import SwiftUI

/// 只编辑未提交的草稿。已保存的 Key 不进入输入框，验证通过才写入。
struct ProviderSettingsCard: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var draft = ""
    @State private var hasStoredKey = false
    @State private var verification: Task<Void, Never>?
    @State private var feedback: String?
    @State private var failure = false
    private let metadata = DeepSeekProvider.metadata

    private var enabled: Bool { environment.settings.isEnabled(metadata.id) }
    private var changing: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(get: { enabled }, set: setEnabled)) {
                Text(metadata.displayName).font(.headline)
                Spacer()
            }
            .toggleStyle(.switch).controlSize(.small)
            .accessibilityLabel("启用 DeepSeek API 余额")
            if enabled {
                SecureField(hasStoredKey ? "已保存，粘贴新 Key 可更换" : "粘贴完整的 sk- 密钥",
                            text: Binding(get: { draft }, set: { cancel(); draft = $0 }))
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("API Key")
                HStack {
                    Button(changing || !hasStoredKey ? "验证并保存" : "测试连接", action: verify)
                        .disabled(verification != nil || (!changing && !hasStoredKey))
                    if hasStoredKey { Button("清除凭据", action: clear) }
                    if verification != nil { ProgressView().controlSize(.small) }
                    Spacer()
                    if let url = metadata.consoleURL { Link("打开控制台", destination: url) }
                }
                if let feedback {
                    Text(feedback).foregroundStyle(failure ? Color.red : Color.green).font(.caption)
                }
                Text("仅用于查询余额。新密钥验证成功后才会替换原密钥。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
        .onAppear { if enabled { readStatus() } }
        .onDisappear { cancel(); draft = "" }
    }

    private func readStatus() {
        hasStoredKey = CredentialStore.loadCredential(for: metadata.id)["apiKey"] != nil
    }

    private func cancel() {
        verification?.cancel()
        verification = nil
        feedback = nil
    }

    private func setEnabled(_ on: Bool) {
        cancel()
        draft = ""
        environment.settings.setEnabled(on, for: metadata.id)
        if on { readStatus() }
        environment.providersDidChange()
    }

    private func clear() {
        cancel()
        draft = ""
        do {
            try CredentialStore.save(ProviderCredential(), for: metadata.id)
        } catch {
            failure = true
            feedback = error.localizedDescription
            return
        }
        readStatus()
        environment.providersDidChange()
    }

    private func verify() {
        cancel()
        let replace = changing
        let candidate = replace ? ProviderCredential(["apiKey": draft]) : CredentialStore.loadCredential(for: metadata.id)
        verification = Task { @MainActor in
            defer { if !Task.isCancelled { verification = nil } }
            do {
                let verified = try await DeepSeekProvider.verify(candidate)
                guard !Task.isCancelled, enabled else { return }
                if replace {
                    try verified.save()
                    hasStoredKey = true
                    draft = ""
                }
                failure = false
                feedback = replace ? "余额查询成功，已保存新 Key" : "余额查询成功"
                environment.store.acceptVerifiedBalance(verified.snapshot)
            } catch {
                guard !Task.isCancelled else { return }
                failure = true
                feedback = error.localizedDescription
            }
        }
    }
}
