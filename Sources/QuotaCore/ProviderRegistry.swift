import Foundation

/// Codex 和 Antigravity 由本机订阅客户端负责。只有 DeepSeek 使用密钥查询。
public enum ProviderRegistry {
    public static let all: [ProviderDescriptor] = [DeepSeekProvider.descriptor]

    public static func descriptor(for id: ProviderID) -> ProviderDescriptor? {
        all.first { $0.id == id }
    }
}
