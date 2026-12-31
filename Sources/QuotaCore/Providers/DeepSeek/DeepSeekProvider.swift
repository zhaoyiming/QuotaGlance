import Foundation
import OSLog

/// DeepSeek 账户余额来源。
///
/// 和千问那边「官方不开放额度接口」不同，DeepSeek 有公开的余额接口：
/// `GET https://api.deepseek.com/user/balance`，用 API Key 做 Bearer 鉴权。
/// 返回的是充值余额（不是套餐窗口），所以这里只填 `QuotaSnapshot.balance`，
/// 不产生任何时间窗口。
public enum DeepSeekProvider: QuotaProvider {
    public static let metadata = ProviderMetadata(
        id: ProviderID("deepseek"),
        vendor: "DeepSeek",
        plan: "API 余额",
        summary: "查询 DeepSeek 开放平台的账户充值余额。",
        consoleURL: URL(string: "https://platform.deepseek.com/"),
        consoleHint: "可在 DeepSeek 控制台创建单独的 API Key。粘贴后点「验证并保存」，查询成功才会替换原 Key。"
    )

    public static let credentialFields: [CredentialField] = [
        CredentialField(
            id: "apiKey",
            title: "API Key",
            hint: "形如 sk-… 的密钥。只用于查余额，不会拿去做模型调用。",
            kind: .secret
        ),
    ]

    private static let endpoint = URL(string: "https://api.deepseek.com/user/balance")!

    /// 校验通过后才允许落盘。调用方在等待期间可能已改写草稿，所以提交前还要检查取消状态。
    struct VerifiedBalance {
        let snapshot: QuotaSnapshot
        fileprivate let credential: ProviderCredential

        func save(using write: (ProviderCredential, ProviderID) throws -> Void = CredentialStore.save(_:for:)) throws {
            try Task.checkCancellation()
            try write(credential, DeepSeekProvider.metadata.id)
        }
    }

    static func verify(_ candidate: ProviderCredential, session: URLSession = .shared) async throws -> VerifiedBalance {
        let snapshot = try await fetchSnapshot(credential: candidate, session: session)
        return VerifiedBalance(snapshot: snapshot, credential: candidate)
    }

    public static func fetchSnapshot(credential: ProviderCredential) async throws -> QuotaSnapshot {
        try await fetchSnapshot(credential: credential, session: .shared)
    }

    /// 带 session 的版本供单测注入 URLProtocol；生产路径用 `.shared`。
    static func fetchSnapshot(
        credential: ProviderCredential,
        session: URLSession
    ) async throws -> QuotaSnapshot {
        guard let apiKey = credential["apiKey"] else {
            throw QuotaError.missingCredential("API Key")
        }

        guard looksLikeKey(apiKey) else {
            throw QuotaError.invalidCredential("API Key 不完整或格式有误，请粘贴完整的 sk- 密钥并验证")
        }

        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let (data, http) = try await ProviderHTTP.send(request, session: session)
        // 服务端的错误正文可能回显密钥，日志和错误提示只使用状态码。
        let logger = Logger(subsystem: SharedStore.widgetBundleIdentifier, category: "deepseek")
        let status = http?.statusCode ?? 0
        guard status != 403 else {
            logger.error("Balance access denied HTTP 403")
            throw QuotaError.api("余额查询被拒绝（HTTP 403），请检查访问权限和网络")
        }
        if status == 401 { logger.error("Balance authentication failed HTTP 401") }
        try ProviderHTTP.validate(
            http,
            authFailure: .invalidCredential("DeepSeek 认证失败（HTTP 401），请检查 API Key"))
        let snapshot = try makeSnapshot(from: data, now: Date())
        logger.notice("Balance refreshed HTTP \(status, privacy: .public)")
        return snapshot
    }

    /// 拦截残缺输入和控制台的脱敏占位符。完整性最终由余额接口确认。
    static func looksLikeKey(_ value: String) -> Bool {
        value.hasPrefix("sk-") && value.count > 3 && value.dropFirst(3).allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
        }
    }

    // MARK: - 解析

    static func makeSnapshot(from data: Data, now: Date = Date()) throws -> QuotaSnapshot {
        let payload: Payload
        do {
            payload = try JSONDecoder().decode(Payload.self, from: data)
        } catch {
            throw QuotaError.decoding("余额响应不是合法 JSON")
        }

        // 账户可能同时有多种币种，优先展示人民币。
        let info = payload.balanceInfos.first { $0.currency == "CNY" }
            ?? payload.balanceInfos.first

        guard let info else {
            throw QuotaError.decoding("响应里没有 balance_infos")
        }
        guard let remaining = Double(info.totalBalance), remaining.isFinite else {
            throw QuotaError.decoding("余额数值无法解析")
        }

        return QuotaSnapshot(
            isAvailable: payload.isAvailable,
            windows: [],
            balance: CreditBalance(remaining: remaining, total: nil, unit: info.currency, label: "账户余额"),
            updatedAt: now)
    }

    private struct Payload: Decodable {
        let isAvailable: Bool
        let balanceInfos: [BalanceInfo]

        enum CodingKeys: String, CodingKey {
            case isAvailable = "is_available"
            case balanceInfos = "balance_infos"
        }
    }

    private struct BalanceInfo: Decodable {
        let currency: String
        /// 官方把金额序列化成字符串，例如 "110.00"。
        let totalBalance: String

        enum CodingKeys: String, CodingKey {
            case currency
            case totalBalance = "total_balance"
        }
    }
}
