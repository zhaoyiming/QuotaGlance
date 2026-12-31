import Foundation
@testable import QuotaCore

enum WidgetSourceTests {
    static let suite = TestSuite("小组件来源过滤", [
        ("主界面与小组件只读取两项订阅和 DeepSeek", testSources),
        ("旧来源不会因为缓存恢复", testLegacy),
        ("关掉余额不展示也不请求", testDisabled),
        ("空缓存补查，新缓存不重复查", testFresh),
        ("订阅和单余额布局按不同周期刷新", testAge),
        ("余额快照冲突时选择最新一份", testOrder),
        ("主应用复用桌面余额，保留不可用状态，忽略旧值和异常时间", testAdoption),
        ("余额鉴权失败时两端都不再显示旧余额，下一轮可自动恢复", testBalanceFailureAndRecovery),
        ("订阅刷新不会掩盖余额失败或覆盖余额的新结果", testBalanceKeepsNewerResult),
    ])

    private static let qwen = WidgetSnapshot(
        id: "qwen-token-plan", vendor: "通义千问", planName: "Lite 轻量版",
        primaryTitle: "每月", primaryRemainingRatio: 0.18, primaryResetsAt: nil,
        balanceRemaining: nil, balanceUnit: nil,
        secondaryWindows: [], remainingDays: 20, updatedAt: Date())

    private static let deepseek = WidgetSnapshot(
        id: "deepseek", vendor: "DeepSeek", planName: "API 余额",
        primaryTitle: nil, primaryRemainingRatio: nil, primaryResetsAt: nil,
        balanceRemaining: 45.54, balanceUnit: "CNY",
        secondaryWindows: [], remainingDays: nil, updatedAt: Date())

    static func testSources() throws {
        try Expect.equal(PlanSource.allCases, [.codex, .antigravity])
        try Expect.equal(ProviderRegistry.all.map(\.id.rawValue), [WidgetSource.id])
        try Expect.equal(WidgetSource.id, "deepseek")
        let intent = SelectSourcesIntent()
        try Expect.isTrue(intent.showPlans && intent.showQuotaNotices && intent.showDeepSeek)
    }

    static func testLegacy() throws {
        for id in ["qwen-token-plan", "cursor", "qoder", "volcengine"] {
            var old = qwen
            old.id = id
            try Expect.isNil(ProviderRegistry.descriptor(for: ProviderID(id)))
            try Expect.isNil(WidgetSource.balance(in: [old], enabled: true))
            try Expect.equal(WidgetSource.balance(in: [old, deepseek], enabled: true), deepseek)
            try Expect.isTrue(WidgetSource.needsRefresh(old, enabled: true, showsPlans: true))
        }
    }

    static func testDisabled() throws {
        try Expect.isNil(WidgetSource.balance(in: [deepseek], enabled: false))
        try Expect.isTrue(!WidgetSource.needsRefresh(nil, enabled: false, showsPlans: true))
        try Expect.isTrue(!WidgetSource.needsRefresh(deepseek, enabled: false, showsPlans: false, now: .distantFuture))
    }

    static func testFresh() throws {
        try Expect.isNil(WidgetSource.balance(in: [], enabled: true))
        try Expect.isTrue(WidgetSource.needsRefresh(nil, enabled: true, showsPlans: true))
        try Expect.isTrue(!WidgetSource.needsRefresh(deepseek, enabled: true, showsPlans: true, now: deepseek.updatedAt))
    }

    static func testAge() throws {
        for plans in [true, false] {
            let due = deepseek.updatedAt.addingTimeInterval(plans ? 300 : 840)
            try Expect.isTrue(!WidgetSource.needsRefresh(deepseek, enabled: true, showsPlans: plans, now: due.addingTimeInterval(-1)))
            try Expect.isTrue(WidgetSource.needsRefresh(deepseek, enabled: true, showsPlans: plans, now: due))
        }
    }

    static func testAdoption() throws {
        let now = Date()
        let result = QuotaSnapshot(isAvailable: false, windows: [],
            balance: CreditBalance(remaining: 1, total: nil, unit: "CNY", label: "账户余额"), updatedAt: now)
        let snapshot = result.widgetSnapshot(id: DeepSeekProvider.metadata.id, vendor: "DeepSeek")
        let roundTrip = try JSONDecoder().decode(WidgetSnapshot.self, from: JSONEncoder().encode(snapshot))
        let adopted = try Expect.notNil(QuotaStore.newerBalance(in: [qwen, roundTrip], after: now.addingTimeInterval(-1), now: now))
        try Expect.equal(adopted.balance?.remaining, 1)
        try Expect.equal(adopted.isAvailable, false)
        try Expect.isNil(QuotaStore.newerBalance(in: [roundTrip], after: now, now: now))
        try Expect.isNil(QuotaStore.newerBalance(in: [roundTrip], after: nil, now: now.addingTimeInterval(-1)))
        try Expect.isNil(QuotaStore.newerBalance(in: [deepseek], after: nil))
        var failed = roundTrip
        failed.errorMessage = "刷新失败"
        try Expect.isNil(QuotaStore.newerBalance(in: [failed], after: nil))
    }

    static func testOrder() throws {
        var old = deepseek
        old.updatedAt = .distantPast
        try Expect.equal(WidgetSource.balance(in: [old, deepseek, qwen], enabled: true), deepseek)
        try Expect.equal(WidgetSource.balance(in: [deepseek, old], enabled: true), deepseek)
    }

    static func testBalanceFailureAndRecovery() throws {
        let metadata = DeepSeekProvider.metadata
        let error = QuotaError.invalidCredential("sensitive")
        let result = ProviderResult(id: metadata.id, metadata: metadata, error: error, isLoading: false)
        let app = try Expect.notNil(QuotaStore.widgetSnapshot(for: result))
        let desktop = try Expect.notNil(QuotaFetcher.widgetFailure(error, for: metadata))
        try Expect.equal(desktop.errorMessage, "检查密钥")
        try Expect.isTrue(app.hasSameContent(as: desktop))
        let failed = SharedStore.mergeSnapshots(cached: [deepseek], fresh: [desktop])
        try Expect.equal(failed.first?.balanceRemaining, nil)
        let later = desktop.updatedAt.addingTimeInterval(900)
        try Expect.isTrue(WidgetSource.needsRefresh(failed.first, enabled: true, showsPlans: true, now: later))
        var success = deepseek
        success.updatedAt = later
        try Expect.equal(SharedStore.mergeSnapshots(cached: failed, fresh: [success]), [success])
        try Expect.equal(QuotaFetcher.widgetFailure(.api("403"), for: metadata)?.errorMessage, "访问受限")
        try Expect.equal(QuotaFetcher.widgetFailure(.network("offline"), for: metadata)?.errorMessage, "刷新失败")
    }

    static func testBalanceKeepsNewerResult() throws {
        var older = deepseek
        older.updatedAt = deepseek.updatedAt.addingTimeInterval(-960)
        older.balanceRemaining = 9
        try Expect.equal(QuotaStore.widgetSnapshotsForPublish(
            disk: [deepseek], fresh: [older], configuredIDs: ["deepseek"]), [deepseek])
        let selected = WidgetSource.balance(in: [qwen, older], enabled: true)
        try Expect.isTrue(WidgetSource.needsRefresh(selected, enabled: true, showsPlans: true, now: deepseek.updatedAt))
    }
}
