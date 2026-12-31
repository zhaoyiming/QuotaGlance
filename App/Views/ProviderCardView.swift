import SwiftUI

struct ProviderCardView: View {
    let result: ProviderResult

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(result.metadata.displayName).font(.headline)
                if result.isLoading { ProgressView().controlSize(.mini) }
                Spacer()
                if let date = result.snapshot?.updatedAt {
                    Text((result.error == nil ? "余额更新于 " : "缓存于 ") + BeijingTime.stamp(date))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(result.error == nil ? Color.secondary : Color.orange)
                }
            }
            if let snapshot = result.snapshot, let balance = snapshot.balance {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(CurrencySymbol.format(balance.remaining, unit: balance.unit))
                        .font(.system(size: 25, weight: .semibold, design: .rounded))
                        .monospacedDigit().privacySensitive()
                    Text(snapshot.isAvailable == false ? "余额不足" : "账户余额")
                        .font(.caption).foregroundStyle(snapshot.isAvailable == false ? Color.orange : Color.secondary)
                }
            }
            if let error = result.error {
                Label(error.localizedDescription, systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.orange)
            } else if result.snapshot == nil {
                Text(result.isLoading ? "正在查询余额…" : "请在下方设置 DeepSeek API Key。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary, lineWidth: 0.5))
    }
}
