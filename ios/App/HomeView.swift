import SwiftUI
import UIKit

struct HomeView: View {
    @Environment(AppState.self) private var state
    @State private var showsTestTyping = false

    var body: some View {
        let today = state.stat(on: Date())
        let pending = state.pendingSetupCount
        ThemedScreen {
            ScreenHeader(title: "kakitori") {
                HeaderPill(text: pending == 0 ? "準備OK" : "準備 あと\(pending)つ", dot: pending == 0)
            }
        } content: {
            VStack(alignment: .leading, spacing: 2) {
                Text(DateText.day(Date()))
                    .font(Theme.font(.subheadline))
                    .foregroundStyle(Theme.subtext)
                Group {
                    if today.characters == 0 {
                        Text("今日はまだ白紙です")
                            .font(Theme.font(30, .heavy, relativeTo: .largeTitle))
                    } else {
                        // 数字だけを大きくする
                        let number = Text(today.characters.formatted())
                            .font(Theme.font(52, .heavy, relativeTo: .largeTitle))
                        Text("今日は \(number) 文字")
                            .font(Theme.font(.body, .bold))
                    }
                }
                .foregroundStyle(Theme.ink)
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 4)

            if state.historyEnabled && !state.historyNoticeSeen {
                HistoryNoticeCard()
            } else if state.needsWordSendNotice {
                // 履歴を残さない設定でも、前の履歴から送る語や登録した語があれば知らせる
                WordSendNoticeCard()
            }

            if pending > 0 { SetupCard() }

            Button { showsTestTyping = true } label: {
                ManuscriptCard(characters: today.characters, count: today.count, entries: state.todayEntries)
            }
            .buttonStyle(.plain)
            .accessibilityHint("試し書きを開きます")

            if state.stats.values.contains(where: { $0.count > 0 }) {
                WeekCard(days: state.lastSevenDays)
            }

            HStack(spacing: 12) {
                SettingTile(label: "話し方", value: state.talkMode == .tap ? "タップで開始・停止" : "長押しで話す")
                SettingTile(label: "整形", value: !state.polishEnabled ? "オフ" : state.isAIReady ? "オン" : state.aiProvider.missingLabel)
            }
            .onTapGesture { state.tab = .settings }

            if !state.entries.isEmpty { RecentCard(entries: Array(state.entries.prefix(3))) }
        }
        .sheet(isPresented: $showsTestTyping) { TestTypingView() }
    }
}

// MARK: - 原稿用紙

/// 今日話した文字が 1 マス 1 文字で入る、200 字詰めの原稿用紙。200 字を超えると次の 1 枚になる
private struct ManuscriptCard: View {
    let characters: Int
    let count: Int
    let entries: [HistoryEntry]

    private static let columns = 20
    private static let rows = 10
    private static let cells = columns * rows

    var body: some View {
        let sheet = max(1, Int((Double(characters) / Double(Self.cells)).rounded(.up)))
        let filled = characters - (sheet - 1) * Self.cells
        let letters = Self.letters(from: entries, filled: filled)
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 4) {
                ForEach(0..<Self.rows, id: \.self) { row in
                    HStack(spacing: 0) {
                        ForEach(0..<Self.columns, id: \.self) { column in
                            let index = row * Self.columns + column
                            ManuscriptCell(letter: letters[index], isFilled: index < filled, isCurrent: index == filled)
                        }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("原稿用紙 \(sheet)枚目、\(filled)マス書いてあります")

            HStack {
                Text(characters == 0 ? "話した文字がここに入ります" : "原稿用紙 \(sheet)枚目")
                Spacer()
                if characters > 0 { Text("\(count)回入力 ·") }
                Text("タップで試し書き").foregroundStyle(Theme.tint)
            }
            .font(Theme.font(.footnote))
            .foregroundStyle(Theme.subtext)
        }
        .card()
    }

    /// いまの 1 枚に入る文字。履歴を残していない・消した分は、文字の無い塗りのマスにする
    private static func letters(from entries: [HistoryEntry], filled: Int) -> [Character?] {
        let text = entries.map(\.text).joined().map { $0.isNewline ? "　" : $0 }
        let shown = Array(text.suffix(filled))
        let blanks = [Character?](repeating: nil, count: filled - shown.count)
        let rest = [Character?](repeating: nil, count: cells - filled)
        return blanks + shown.map(Optional.some) + rest
    }
}

private struct ManuscriptCell: View {
    let letter: Character?
    let isFilled: Bool
    let isCurrent: Bool

    var body: some View {
        Rectangle()
            .fill(isCurrent ? Theme.accent : isFilled ? Theme.filled : .clear)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let letter {
                    Text(String(letter))
                        .font(Theme.cell(11.5))
                        .minimumScaleFactor(0.5)
                        .foregroundStyle(Theme.ink)
                }
            }
            .overlay(Rectangle().stroke(Theme.grid, lineWidth: 1))
    }
}

// MARK: - 7日間

private struct WeekCard: View {
    let days: [DayPoint]

    var body: some View {
        let most = max(1, days.map(\.stat.characters).max() ?? 1)
        let total = days.reduce(0) { $0 + $1.stat.characters }
        VStack(alignment: .leading, spacing: 10) {
            CardLabel(title: "この7日間", detail: "\(total.formatted())文字")
            HStack(alignment: .bottom, spacing: 10) {
                ForEach(days) { day in
                    let isToday = Calendar.current.isDateInToday(day.date)
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(isToday ? Theme.accent : Theme.muted)
                            .frame(height: max(4, 56 * CGFloat(day.stat.characters) / CGFloat(most)))
                        Text(DateText.weekday(day.date))
                            .font(Theme.font(.caption, isToday ? .bold : .regular))
                            .foregroundStyle(isToday ? Theme.ink : Theme.subtext)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(DateText.day(day.date))、\(day.stat.characters)文字")
                }
            }
            .frame(height: 80, alignment: .bottom)
        }
        .card()
    }
}

// MARK: - 準備

private struct SetupCard: View {
    @Environment(AppState.self) private var state
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardLabel(title: "使い始める準備", detail: nil)
                .padding(.bottom, 4)
            CardRow(title: "マイクと音声認識の許可") {
                if state.micGranted && state.speechGranted {
                    Text("済み")
                } else {
                    Button("許可する") { state.requestPermissions() }.buttonStyle(AccentButtonStyle())
                }
            }
            CardRow(title: "日本語の認識モデル") {
                switch state.speechModel.state {
                case .installed:
                    Text("済み")
                case .downloading(let fraction):
                    Text("\(Int(fraction * 100))%")
                case .checking:
                    Text("確認中…")
                case .unsupported:
                    Text("この端末は非対応")
                case .notInstalled, .failed:
                    Button("ダウンロード") { Task { await state.speechModel.download() } }
                        .buttonStyle(AccentButtonStyle())
                }
            }
            CardRow(title: "キーボードを追加する") {
                if state.keyboardSeen {
                    Text("済み")
                } else {
                    Button("設定を開く") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .buttonStyle(AccentButtonStyle())
                }
            }
            if state.polishEnabled {
                CardRow(title: state.aiProvider == .claude ? "APIキー（整形に使う）" : "ChatGPT のログイン（整形に使う）") {
                    if state.isAIReady {
                        Text("済み")
                    } else {
                        Button(state.aiProvider == .claude ? "入力する" : "ログインする") {
                            state.tab = state.aiProvider == .claude ? .settings : .ai
                        }.buttonStyle(AccentButtonStyle(prominent: false))
                    }
                }
            }
            if !state.keyboardSeen {
                Text("設定 > 一般 > キーボード > キーボード > 新しいキーボードを追加 で kakitori を追加し、フルアクセスをオンにしてください。一度キーボードを開くと「済み」になります。")
                    .font(Theme.font(.footnote))
                    .foregroundStyle(Theme.subtext)
                    .padding(.top, 8)
            }
        }
        .card(padding: 14)
    }
}

// MARK: - 履歴の案内

private struct HistoryNoticeCard: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardLabel(title: "入力した文はこの iPhone に残ります", detail: nil)
            Text("話した文を、履歴で見返せるように新しい\(InputHistory.limit)件まで残します。入力しないまま終わった文も「未入力」として残ります。手で打った文は残さず、単語帳の候補に使う語と回数だけを持ちます。履歴の文は外部へ送りませんが、整形がオンのときは、よく出るカタカナ語と英字の語を 「AI」で選んだ提供元（Anthropic か OpenAI）の API へ送って固有名詞かを判定し、固有名詞は単語帳に自動で登録して整形にも使います。判定の送信は「わかった」を押すまで始めません。残したくないときは設定で止められます。")
                .font(Theme.font(.footnote))
                .foregroundStyle(Theme.subtext)
            HStack(spacing: 8) {
                Button("わかった") {
                    state.historyNoticeSeen = true
                    state.wordSendNoticeSeen = true
                }
                    .buttonStyle(AccentButtonStyle())
                // 止めるために開く人がいるので、単語の送信はまだ確認済みにしない
                Button("設定を開く") {
                    state.historyNoticeSeen = true
                    state.tab = .settings
                }
                .buttonStyle(AccentButtonStyle(prominent: false))
            }
        }
        .card(padding: 14)
    }
}

private struct WordSendNoticeCard: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardLabel(title: "よく出る固有名詞を単語帳に登録します", detail: nil)
            Text("履歴によく出る固有名詞を単語帳に自動で登録します。整形がオンのときは、よく出るカタカナ語と英字の語を判定のために、登録した単語を整形のために 「AI」で選んだ提供元（Anthropic か OpenAI）の API へ送ります（履歴の文そのものは送りません）。判定の送信は「わかった」を押すまで始めません。送りたくないときは設定で整形をオフにでき、登録した語は単語帳で削除できます。")
                .font(Theme.font(.footnote))
                .foregroundStyle(Theme.subtext)
            HStack(spacing: 8) {
                Button("わかった") { state.wordSendNoticeSeen = true }
                    .buttonStyle(AccentButtonStyle())
                Button("設定を開く") { state.tab = .settings }
                .buttonStyle(AccentButtonStyle(prominent: false))
            }
        }
        .card(padding: 14)
    }
}

// MARK: - 今の設定・最近の入力

private struct SettingTile: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(Theme.font(.caption)).foregroundStyle(Theme.subtext)
            Text(value).font(Theme.font(.subheadline, .bold)).foregroundStyle(Theme.ink)
        }
        .card(padding: 13)
        .accessibilityElement(children: .combine)
        .accessibilityHint("設定を開きます")
    }
}

private struct RecentCard: View {
    @Environment(AppState.self) private var state
    let entries: [HistoryEntry]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("最近の入力").font(Theme.font(.subheadline, .bold)).foregroundStyle(Theme.ink)
                Spacer()
                Button("すべて見る") { state.tab = .history }
                    .font(Theme.font(.footnote))
                    .foregroundStyle(Theme.tint)
            }
            .padding(.bottom, 4)
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                EntryText(entry: entry, showsDivider: index > 0)
            }
        }
        .card(padding: 14)
    }
}

/// 時刻・文字数・修正ありの印（整形か単語帳で認識結果から変わった）と、入力した文。ホームと履歴で使う
struct EntryText: View {
    let entry: HistoryEntry
    var showsDivider = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsDivider { Theme.line.frame(height: 1) }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 10) {
                    Text(DateText.time(entry.date))
                    Text("\(entry.text.count)文字")
                    if entry.isHeld == true {
                        Text("未入力").font(Theme.font(.caption, .bold)).foregroundStyle(Theme.danger)
                    }
                    if entry.raw != nil {
                        Text("修正あり").font(Theme.font(.caption, .bold)).foregroundStyle(Theme.tint)
                    }
                }
                .font(Theme.font(.caption))
                .foregroundStyle(Theme.subtext)
                Text(entry.text)
                    .foregroundStyle(Theme.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 11)
        }
    }
}

struct CardLabel: View {
    let title: String
    let detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(Theme.font(.subheadline, .bold)).foregroundStyle(Theme.ink)
            Spacer()
            if let detail {
                Text(detail).font(Theme.font(.footnote)).foregroundStyle(Theme.subtext)
            }
        }
    }
}
