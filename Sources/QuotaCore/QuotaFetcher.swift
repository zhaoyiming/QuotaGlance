import Foundation

/// 抓取器。主应用和小组件都用它，小组件因此**不依赖主应用运行**就能拿到新数据
/// （天气小组件就是这个模式：由系统调度唤醒扩展自己去请求）。
public enum QuotaFetcher {
    /// 用共享容器里的凭据抓一个来源。
    public static func fetch(_ provider: ProviderDescriptor) async -> (QuotaSnapshot?, QuotaError?) {
        await fetch(provider, using: CredentialStore.loadCredential(for: provider.id))
    }

    private static func fetch(
        _ provider: ProviderDescriptor, using stored: ProviderCredential
    ) async -> (QuotaSnapshot?, QuotaError?) {
        let credential = stored.resolvingDefaults(for: provider.credentialFields)
        guard credential.isComplete(for: provider.credentialFields) else {
            let names = missingCredentialNames(
                for: provider.credentialFields,
                credential: credential)
                .joined(separator: "、")
            return (nil, .missingCredential(names))
        }
        do {
            let snapshot = try await provider.fetchSnapshot(credential: credential)
            return (snapshot, nil)
        } catch let error as QuotaError {
            return (nil, error)
        } catch {
            return (nil, .network(error.localizedDescription))
        }
    }

    /// 去重后的缺失必填字段名，用于「请先在设置中填写…」提示。
    static func missingCredentialNames(
        for fields: [CredentialField],
        credential: ProviderCredential
    ) -> [String] {
        fields
            .filter { !$0.isOptional && credential[$0.id] == nil && $0.defaultValue == nil }
            .map(\.title)
    }

    /// 抓所有**已配置凭据**的来源，直接产出小组件快照。
    public static func fetchAllWidgetSnapshots() async -> [WidgetSnapshot] {
        await fetchWidgetSnapshots(ids: nil)
    }

    /// 小组件抓取来源的过滤策略：共享启用列表 + 凭据完整 + 当前勾选的 ids。
    ///
    /// 纯函数，便于单测；共享启用列表为 nil 时退回旧版本的「只看凭据」。
    static func selectWidgetProviders(
        ids: Set<String>?,
        enabled: Set<String>?,
        configured: Set<String>
    ) -> [ProviderDescriptor] {
        ProviderRegistry.all.filter { provider in
            (enabled?.contains(provider.id.rawValue) ?? true)
                && configured.contains(provider.id.rawValue)
                && (ids == nil || ids!.contains(provider.id.rawValue))
        }
    }

    /// 单一余额来源无需并发任务组。密钥读不到时保留原缓存，切换密钥时丢弃旧响应。
    public static func fetchWidgetSnapshots(ids: Set<String>?) async -> [WidgetSnapshot] {
        let id = DeepSeekProvider.metadata.id
        guard ids?.contains(id.rawValue) != false, WidgetSource.balanceEnabled() else { return [] }
        let credential = CredentialStore.loadCredential(for: id)
        guard credential.isComplete(for: DeepSeekProvider.credentialFields) else { return [] }
        let (snapshot, error) = await fetch(DeepSeekProvider.descriptor, using: credential)
        guard credential == CredentialStore.loadCredential(for: id), WidgetSource.balanceEnabled() else { return [] }
        let metadata = DeepSeekProvider.metadata
        let item = snapshot?.widgetSnapshot(id: id, vendor: metadata.vendor, title: metadata.displayName)
            ?? widgetFailure(error, for: metadata)
        return item.map { [$0] } ?? []
    }

    /// 两端共用错误提示。只写固定文案，不能把服务端返回的密钥片段带上桌面。
    static func widgetFailure(
        _ error: QuotaError?, for metadata: ProviderMetadata, planName: String? = nil
    ) -> WidgetSnapshot? {
        guard let error else { return nil }
        if case .sessionExpired = error {
            return .loginExpired(id: metadata.id, vendor: metadata.vendor,
                                 title: metadata.displayName, planName: planName)
        }
        guard metadata.id == DeepSeekProvider.metadata.id else { return nil }
        let message: String
        switch error {
        case .invalidCredential, .missingCredential: message = "检查密钥"
        case .api: message = "访问受限"
        default: message = "刷新失败"
        }
        return WidgetSnapshot(id: metadata.id.rawValue, vendor: metadata.vendor,
                              title: metadata.displayName, errorMessage: message)
    }
}

/// 时间线和按钮共享一次请求与一次写盘，读取失败不会清空已存余额。
actor WidgetFetchCoordinator {
    static let shared = WidgetFetchCoordinator()
    private var inFlight: Task<WidgetSnapshot?, Never>?

    func refresh() async -> WidgetSnapshot? {
        if let inFlight { return await inFlight.value }
        let task = Task<WidgetSnapshot?, Never> {
            let fresh = await QuotaFetcher.fetchAllWidgetSnapshots()
            guard let balance = fresh.first else { return nil }
            return SharedStore.saveMerging(fresh, keeping: [balance.id]).first
        }
        inFlight = task
        defer { inFlight = nil }
        return await task.value
    }
}
