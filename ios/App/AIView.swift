import SwiftUI

/// 整形に使っている AI のモデルと、使用量・利用料の目安。記録はキーボードが書く（`AIUsage`）
struct AIView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let model = AIModel.polish
        let month = DateText.month(Date())
        let used = state.aiTokensThisMonth
        let needsKey = state.polishEnabled && !state.hasAPIKey
        ThemedScreen {
            ScreenHeader(title: "AI") {
                HeaderPill(text: needsKey ? "キー未設定" : state.polishEnabled ? "整形オン" : "整形オフ",
                           dot: state.polishEnabled && !needsKey)
            }
        } content: {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(month)の利用料（目安）")
                    .font(Theme.font(.subheadline))
                    .foregroundStyle(Theme.subtext)
                Text(Self.dollars(state.aiCostThisMonth))
                    .font(Theme.font(44, .heavy, relativeTo: .largeTitle))
                    .foregroundStyle(Theme.ink)
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 4)
            .accessibilityElement(children: .combine)

            if needsKey {
                VStack(alignment: .leading, spacing: 10) {
                    Text("整形に使う API キーが未設定です")
                        .font(Theme.font(.subheadline))
                        .foregroundStyle(Theme.ink)
                    Button("設定を開く") { state.tab = .settings }.buttonStyle(AccentButtonStyle())
                }
                .card()
            }

            if state.aiLastSevenDays.contains(where: { $0.tokens > 0 }) {
                DailyTokensCard(days: state.aiLastSevenDays)
            }

            SectionTitle("使っているモデル")
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.name).font(Theme.font(.headline, .bold)).foregroundStyle(Theme.ink)
                    Text("\(model.provider) ・ 文の整形と単語の判定").font(Theme.font(.footnote)).foregroundStyle(Theme.subtext)
                }
                .padding(.vertical, 10)
                CardRow(title: "入力の単価") { Text(Self.price(model.inputPrice)) }
                CardRow(title: "出力の単価") { Text(Self.price(model.outputPrice)) }
            }
            .card(padding: 2)

            SectionTitle("\(month)の使用量")
            VStack(spacing: 0) {
                CardRow(title: "回数", divider: false) { Text("\(used.count.formatted())回") }
                CardRow(title: "入力トークン") { Self.tokens(used.input, cost: state.aiInputCostThisMonth) }
                CardRow(title: "出力トークン") { Self.tokens(used.output, cost: state.aiOutputCostThisMonth) }
                CardRow(title: "合計") {
                    Text(Self.dollars(state.aiCostThisMonth))
                        .font(Theme.font(.body, .bold))
                        .foregroundStyle(Theme.ink)
                }
            }
            .card(padding: 2)
            SectionNote("トークン数と単価から計算した目安です。時間切れや中断で結果を受け取れなかった分は含みません。正確な請求額は Claude Console で確認してください。")
        }
        // 試し書きの整形も数えるので、アプリを離れなくても増える
        .onAppear { state.refreshAIUsage() }
    }

    /// トークン数の下に、その分の金額を添える
    private static func tokens(_ count: Int, cost: Double) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(count.formatted())
            Text(dollars(cost)).font(Theme.font(.footnote))
        }
        .padding(.vertical, 4)
    }

    fileprivate static func dollars(_ value: Double) -> String {
        value > 0 && value < 0.01 ? "$0.01未満" : String(format: "$%.2f", value)
    }

    private static func price(_ value: Double) -> String {
        "$\(value.formatted()) / 100万トークン"
    }
}

// MARK: - 1日ごとの使用量

private struct DailyTokensCard: View {
    let days: [AIDayPoint]

    var body: some View {
        let most = max(1, days.map(\.tokens).max() ?? 1)
        let total = days.reduce(0) { $0 + $1.tokens }
        let totalTokens = "7日間で \(Self.short(total))トークン"
        let totalCost = AIView.dollars(days.reduce(0) { $0 + $1.cost })
        VStack(alignment: .leading, spacing: 10) {
            // 1 行に収まらない幅や文字の大きさでは、合計を見出しの下へ送る
            ViewThatFits(in: .horizontal) {
                CardLabel(title: "1日ごとの使用量", detail: "\(totalTokens) ・ \(totalCost)")
                VStack(alignment: .leading, spacing: 2) {
                    CardLabel(title: "1日ごとの使用量", detail: nil)
                    Text("\(totalTokens) ・ \(totalCost)")
                        .font(Theme.font(.footnote))
                        .foregroundStyle(Theme.subtext)
                }
            }
            HStack(alignment: .bottom, spacing: 10) {
                ForEach(days) { day in
                    let isToday = Calendar.current.isDateInToday(day.date)
                    VStack(spacing: 4) {
                        Text(Self.short(day.tokens))
                            .font(Theme.font(.caption2))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        if day.tokens > 0 {
                            Text(Self.shortDollars(day.cost))
                                .font(Theme.font(.caption2, .bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                        }
                        RoundedRectangle(cornerRadius: 6)
                            .fill(isToday ? Theme.accent : Theme.muted)
                            .frame(height: max(4, 56 * CGFloat(day.tokens) / CGFloat(most)))
                        Text(DateText.weekday(day.date))
                            .font(Theme.font(.caption, isToday ? .bold : .regular))
                    }
                    .foregroundStyle(isToday ? Theme.ink : Theme.subtext)
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(DateText.day(day.date))、\(day.tokens)トークン、\(AIView.dollars(day.cost))")
                }
            }
        }
        .card()
    }

    /// 棒の上は幅が狭いので、少額は記号で書く
    private static func shortDollars(_ value: Double) -> String {
        value < 0.01 ? "<$0.01" : AIView.dollars(value)
    }

    /// 9,800 や 1.5万
    private static func short(_ tokens: Int) -> String {
        tokens < 10_000 ? tokens.formatted() : String(format: "%.1f万", Double(tokens) / 10_000)
    }
}
