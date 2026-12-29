import Security
import SwiftUI

/// 整形に使っている AI のモデルと、使用量・利用料の目安。記録はキーボードが書く（`AIUsage`）
struct AIView: View {
    @Environment(AppState.self) private var state
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        @Bindable var state = state
        let model = state.aiProvider.model
        let month = DateText.month(Date())
        let claude = state.aiSummaryThisMonth(.claude)
        let chatGPT = state.aiSummaryThisMonth(.chatGPT)
        let isMissing = state.polishEnabled && !state.isAIReady
        ThemedScreen {
            ScreenHeader(title: "AI") {
                HeaderPill(text: isMissing ? state.aiProvider.missingLabel : state.polishEnabled ? "整形オン" : "整形オフ",
                           dot: state.polishEnabled && !isMissing, dotColor: state.aiProvider.color)
            }
        } content: {
            Text("\(month)の利用料（目安）")
                .font(Theme.font(.subheadline))
                .foregroundStyle(Theme.subtext)
                .padding(.horizontal, 4)

            // 文字を大きくしているときは、2枚を縦に積む
            let tiles = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            tiles {
                CostTile(source: .claude, title: "Claude API", cost: claude.cost,
                         note: "API の請求の目安", isSelected: state.aiProvider == .claude)
                CostTile(source: .chatGPT, title: "ChatGPT", cost: chatGPT.cost,
                         note: "従量課金だった場合。請求はありません", isSelected: state.aiProvider == .chatGPT)
            }
            .fixedSize(horizontal: false, vertical: true)

            if isMissing, state.aiProvider == .claude {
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

            SectionTitle("使う AI")
            VStack(alignment: .leading, spacing: 8) {
                CapsulePicker(selection: $state.aiProvider,
                              options: [(.claude, "Claude API"), (.chatGPT, "ChatGPT のプラン")],
                              fill: \.color, onFill: \.onColor)
                if state.aiProvider == .chatGPT { ChatGPTAccountRows() }
            }
            .card(padding: 12)
            SectionNote(state.aiProvider == .claude
                ? "認識した文字・単語帳の単語・「声で指示」で選んだ文などを Anthropic の API へ送ります。自分の API キーの利用料がかかります"
                : "認識した文字・単語帳の単語・「声で指示」で選んだ文などを OpenAI の API へ送ります。ChatGPT の Plus か Pro のプランの利用枠を使い、API の利用料はかかりません。Claude より時間がかかり、長い文ほど差が出ます。枠を使い切ったときや使えないアカウントでは、認識した文字をそのまま入力します")

            SectionTitle("使っているモデル")
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Circle().fill(model.source.color).frame(width: 8, height: 8)
                        Text(model.name).font(Theme.font(.headline, .bold)).foregroundStyle(Theme.ink)
                    }
                    Text("\(model.provider) ・ 文の整形と単語の判定").font(Theme.font(.footnote)).foregroundStyle(Theme.subtext)
                }
                .padding(.vertical, 10)
                if model.isPlan {
                    CardRow(title: "支払い") { Text("ChatGPT のプランの枠（従量の請求なし）") }
                }
                CardRow(title: "入力の単価") { Text(Self.price(model.inputPrice)) }
                CardRow(title: "出力の単価") { Text(Self.price(model.outputPrice)) }
            }
            .card(padding: 2)

            SectionTitle("\(month)の使用量")
            MonthTable(claude: claude, chatGPT: chatGPT)
                .card(padding: 10)
            SectionNote("トークン数と単価から計算した目安です。ChatGPT の金額は、同じ量を API の従量課金で使った場合の換算です（プランの枠を使うので請求はありません。キャッシュの割引は数えません）。時間切れや中断で結果を受け取れなかった分は含みません。Claude の正確な請求額は Claude Console で確認してください。")

            SectionTitle("ステータスハブ")
            NavigationLink {
                UsageSendView()
            } label: {
                CardRow(title: "使用量を送る", divider: false) { Text("\(usageSummary) ›") }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .card(padding: 2)
            SectionNote("日付・モデル名・回数・トークン数だけを AIDE へ送り、ステータスハブに表示します。話した内容や入力した文は送りません。")
        }
        // 試し書きの整形も数えるので、アプリを離れなくても増える
        .onAppear { state.refreshAIUsage() }
    }

    private var usageSummary: String {
        guard state.hasUsageToken else { return "未設定" }
        if state.usageSendStatus.error != nil { return "送れませんでした" }
        return state.usageSendStatus.sentAt.map { "送信済み \(Self.sentAt($0))" } ?? "未送信"
    }

    /// 今日なら時刻、それより前は日付と時刻
    fileprivate static func sentAt(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? DateText.time(date) : "\(DateText.day(date)) \(DateText.time(date))"
    }

    /// 1セント未満は3桁にする（ChatGPT の換算はこの桁になりやすい）
    fileprivate static func dollars(_ value: Double) -> String {
        if value > 0, value < 0.001 { return "$0.001未満" }
        return String(format: value > 0 && value < 0.01 ? "$%.3f" : "$%.2f", value)
    }

    private static func price(_ value: Double) -> String {
        "$\(value.formatted()) / 100万トークン"
    }
}

// MARK: - ステータスハブへの送信

private struct UsageSendView: View {
    @Environment(AppState.self) private var state
    @State private var input = ""
    @State private var error: String?
    @State private var isSending = false

    var body: some View {
        let status = state.usageSendStatus
        Form {
            Section {
                LabeledContent("状態", value: !state.hasUsageToken ? "未設定"
                    : status.error != nil ? "送れませんでした" : status.sentAt == nil ? "未送信" : "送信済み")
                if let sentAt = status.sentAt {
                    LabeledContent("最後に送れた日時", value: AIView.sentAt(sentAt))
                }
                SecureField(state.hasUsageToken ? "新しいトークンを貼り付け" : "送信用トークンを貼り付け", text: $input)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("保存して送る") { save() }
                    .disabled(trimmed.isEmpty || isSending)
                if state.hasUsageToken {
                    Button("今すぐ送る") { send() }
                        .disabled(isSending)
                    Button("トークンを削除（送るのをやめる）", role: .destructive) { delete() }
                }
                if let message = error ?? status.error {
                    Text(message).foregroundStyle(Theme.danger)
                }
            } footer: {
                Text("1Password の保管庫「apps」の項目「aide」にある kakitori-usage-token を貼ります。この iPhone のキーチェーンに保存し、画面やログには出しません。このトークンでできるのは使用量の書き込みだけです。\n保存すると、整形を使った後と本体アプリを開いたときに送ります。過去の分は60日前まで送ります。")
                    .font(Theme.font(.footnote))
            }
            .listRowBackground(Theme.card)
        }
        .tint(Theme.tint)
        .themedSubpage("ステータスハブ")
        .onAppear { state.refreshUsageStatus() }
    }

    private var trimmed: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() {
        let status = AIUsageSender.saveToken(trimmed)
        state.refreshUsageStatus()
        guard status == errSecSuccess else {
            error = "保存できませんでした（status=\(status)）"
            return
        }
        input = ""
        send()
    }

    private func send() {
        error = nil
        isSending = true
        Task {
            await state.sendUsage(force: true)
            isSending = false
        }
    }

    private func delete() {
        let status = AIUsageSender.deleteToken()
        error = status == errSecSuccess ? nil : "削除できませんでした（status=\(status)）"
        state.refreshUsageStatus()
    }
}

// MARK: - ChatGPT のログイン

private struct ChatGPTAccountRows: View {
    @Environment(AppState.self) private var state
    @Environment(\.openURL) private var openURL
    @State private var isWorking = false
    @State private var message: String?
    @State private var showsPlanNotice = false
    @State private var confirmingLogOut = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardRow(title: state.isChatGPTLoggedIn ? "ログイン済み" : "未ログイン", divider: false) {
                if isWorking {
                    ProgressView()
                } else if state.isChatGPTLoggedIn {
                    logOutButton
                } else {
                    Button("ChatGPT で続ける") { logIn() }.buttonStyle(AccentButtonStyle())
                }
            }
            if state.isChatGPTLoggedIn {
                CardRow(title: "ChatGPT のプランを使用中") {
                    Button("利用枠を管理") { openURL(ChatGPTAccount.usageURL) }
                        .buttonStyle(AccentButtonStyle(prominent: false))
                }
            }
            // ログインが切れた後に別のアカウントへ替えるには、先にログアウトが要る
            if !state.isChatGPTLoggedIn, state.isChatGPTRegistered, !isWorking {
                CardRow(title: "別のアカウントを使う") { logOutButton }
            }
            if let message {
                Text(message)
                    .font(Theme.font(.footnote))
                    .foregroundStyle(Theme.danger)
                    .padding(.vertical, 6)
            }
        }
        .padding(.horizontal, 6)
        .alert("ChatGPT のプランを使います", isPresented: $showsPlanNotice) {
            Button("わかった") {}
        } message: {
            Text("整形・声で指示・固有名詞の判定に、ChatGPT のプランの利用枠を使います。使った量の確認と上限の設定は「利用枠を管理」からできます。")
        }
        .confirmationDialog("ChatGPT からログアウトしますか？", isPresented: $confirmingLogOut, titleVisibility: .visible) {
            Button("ログアウト", role: .destructive) { logOut() }
        }
    }

    private var logOutButton: some View {
        Button("ログアウト") { confirmingLogOut = true }.buttonStyle(AccentButtonStyle(prominent: false))
    }

    private func logIn() {
        isWorking = true
        message = nil
        Task {
            do {
                try await ChatGPTLogin().run()
                showsPlanNotice = true
            } catch {
                message = (error as? ChatGPTLogin.Failure).map(\.message) ?? "ログインできませんでした"
            }
            isWorking = false
            state.refreshStatus()
        }
    }

    private func logOut() {
        isWorking = true
        message = nil
        Task {
            if await !ChatGPTAccount.logOut() {
                message = "この iPhone からは消しましたが、OpenAI 側の取り消しを確かめられませんでした。ChatGPT の設定で kakitori の接続を外してください"
            }
            isWorking = false
            state.refreshStatus()
        }
    }
}

// MARK: - 今月の利用料

/// 提供元1つ分の今月の利用料。選んでいる方を提供元の色で囲む
private struct CostTile: View {
    let source: AIProvider
    let title: String
    let cost: Double
    let note: String
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(source.color).frame(width: 8, height: 8)
                Text(title).font(Theme.font(.footnote, .bold))
                if isSelected {
                    Text("使用中")
                        .font(Theme.font(.caption2, .bold))
                        .foregroundStyle(source.onColor)
                        .padding(.horizontal, 6)
                        .background(source.color, in: .capsule)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(Theme.ink)
            Text(AIView.dollars(cost))
                .font(Theme.font(32, .heavy, relativeTo: .largeTitle))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .foregroundStyle(isSelected ? Theme.ink : Theme.subtext)
            Text(note)
                .font(Theme.font(.caption2))
                .foregroundStyle(Theme.subtext)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(isSelected ? source.filled : Theme.card, in: .rect(cornerRadius: Theme.radius))
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(source.color, lineWidth: 2)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 今月の使用量

/// Claude と ChatGPT を2列に並べた表
private struct MonthTable: View {
    let claude: AIUsageSummary
    let chatGPT: AIUsageSummary

    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 0) {
            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                heading(.claude, "Claude")
                heading(.chatGPT, "ChatGPT")
            }
            .padding(.vertical, 6)
            row("回数") { cell("\($0.used.count.formatted())回") }
            row("入力トークン") { cell($0.used.input.formatted(), detail: AIView.dollars($0.inputCost)) }
            row("出力トークン") { cell($0.used.output.formatted(), detail: AIView.dollars($0.outputCost)) }
            row("合計") { cell(AIView.dollars($0.cost), isTotal: true) }
        }
    }

    private func heading(_ source: AIProvider, _ title: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(source.color).frame(width: 8, height: 8)
            Text(title).font(Theme.font(.footnote, .bold)).foregroundStyle(Theme.ink)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    @ViewBuilder
    private func row(_ title: String, @ViewBuilder value: (AIUsageSummary) -> some View) -> some View {
        Theme.line.frame(height: 1).gridCellUnsizedAxes(.horizontal)
        GridRow {
            Text(title)
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .gridColumnAlignment(.leading)
            value(claude)
            value(chatGPT)
        }
        .frame(minHeight: 48)
    }

    private func cell(_ text: String, detail: String? = nil, isTotal: Bool = false) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(text)
                .font(Theme.font(.body, isTotal ? .bold : .regular))
                .foregroundStyle(isTotal ? Theme.ink : Theme.subtext)
            if let detail {
                Text(detail).font(Theme.font(.footnote)).foregroundStyle(Theme.subtext)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.vertical, 4)
    }
}

// MARK: - 1日ごとの使用量

private struct DailyTokensCard: View {
    let days: [AIDayPoint]

    var body: some View {
        let most = max(1, days.map(\.tokens).max() ?? 1)
        let totalTokens = "7日間で \(Self.short(days.reduce(0) { $0 + $1.tokens }))トークン"
        VStack(alignment: .leading, spacing: 10) {
            // 1 行に収まらない幅や文字の大きさでは、合計を見出しの下へ送る
            ViewThatFits(in: .horizontal) {
                CardLabel(title: "1日ごとの使用量", detail: totalTokens)
                VStack(alignment: .leading, spacing: 2) {
                    CardLabel(title: "1日ごとの使用量", detail: nil)
                    Text(totalTokens)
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
                        cost(day.claude, of: .claude)
                        cost(day.chatGPT, of: .chatGPT)
                        bar(day, most: most)
                        Text(DateText.weekday(day.date))
                            .font(Theme.font(.caption, isToday ? .bold : .regular))
                    }
                    .foregroundStyle(isToday ? Theme.ink : Theme.subtext)
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(DateText.day(day.date))、\(day.tokens)トークン、Claude \(AIView.dollars(day.claude.cost))、ChatGPT の従量換算 \(AIView.dollars(day.chatGPT.cost))")
                }
            }
            // 凡例を兼ねた 7 日間の金額。横に収まらなければ縦に並べる
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { legend }
                VStack(alignment: .leading, spacing: 4) { legend }
            }
        }
        .card()
    }

    @ViewBuilder
    private var legend: some View {
        legendItem(.claude, "Claude \(AIView.dollars(days.reduce(0) { $0 + $1.claude.cost }))")
        legendItem(.chatGPT, "ChatGPT（従量換算） \(AIView.dollars(days.reduce(0) { $0 + $1.chatGPT.cost }))")
    }

    private func legendItem(_ source: AIProvider, _ text: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(source.color).frame(width: 8, height: 8)
            Text(text).font(Theme.font(.caption)).foregroundStyle(Theme.subtext)
        }
    }

    /// その日に使った提供元だけ、棒の上に金額を出す
    @ViewBuilder
    private func cost(_ summary: AIUsageSummary, of source: AIProvider) -> some View {
        if summary.used.total > 0 {
            Text(Self.shortDollars(summary.cost))
                .font(Theme.font(.caption2, .bold))
                .foregroundStyle(source.textColor)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
    }

    /// 下が Claude、上が ChatGPT の積み上げ。使っていない日は細い線だけ
    @ViewBuilder
    private func bar(_ day: AIDayPoint, most: Int) -> some View {
        if day.tokens == 0 {
            RoundedRectangle(cornerRadius: 6).fill(Theme.muted).frame(height: 4)
        } else {
            let height = max(4, 56 * CGFloat(day.tokens) / CGFloat(most))
            let chatGPT = height * CGFloat(day.chatGPT.used.total) / CGFloat(day.tokens)
            VStack(spacing: 0) {
                AIProvider.chatGPT.color.frame(height: chatGPT)
                AIProvider.claude.color.frame(height: height - chatGPT)
            }
            .clipShape(.rect(cornerRadius: 6))
        }
    }

    /// 棒の上は幅が狭いので、少額は記号で書く
    private static func shortDollars(_ value: Double) -> String {
        value > 0 && value < 0.001 ? "<$0.001" : AIView.dollars(value)
    }

    /// 9,800 や 1.5万
    private static func short(_ tokens: Int) -> String {
        tokens < 10_000 ? tokens.formatted() : String(format: "%.1f万", Double(tokens) / 10_000)
    }
}
