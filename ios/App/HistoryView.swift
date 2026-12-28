import SwiftUI
import UIKit

/// 入力した文を日付ごとに並べる。行を押すと認識結果と、コピー・共有・削除が出る
struct HistoryView: View {
    @Environment(AppState.self) private var state
    @State private var expanded: HistoryEntry.ID?
    @State private var searching = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        let days = groupedByDay(filtered)
        List {
            ForEach(days) { group in
                Section {
                    ForEach(group.entries) { entry in
                        row(entry)
                            .listRowBackground(Theme.card)
                            .listRowSeparatorTint(Theme.line)
                            .swipeActions {
                                Button("削除", role: .destructive) { delete(entry) }
                            }
                    }
                } header: {
                    HStack(alignment: .firstTextBaseline) {
                        Text(DateText.relativeDay(group.day))
                            .font(Theme.font(.headline, .bold))
                            .foregroundStyle(Theme.ink)
                        Spacer()
                        Text("\(InputHistory.enteredTexts(in: group.entries).reduce(0) { $0 + $1.count }.formatted())文字")
                            .font(Theme.font(.footnote))
                            .foregroundStyle(Theme.subtext)
                    }
                    .textCase(nil)
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(12)
        .scrollContentBackground(.hidden)
        .overlay { emptyState }
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .background { Theme.background.ignoresSafeArea() }
        .toolbar(.hidden, for: .navigationBar)
        .animation(.snappy, value: expanded)
    }

    // MARK: - ヘッダー

    private var header: some View {
        ScreenHeader(title: "履歴") {
            if searching {
                TextField("文を探す", text: $query)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 40)
                    .background(Theme.card, in: .capsule)
            } else {
                HeaderPill(text: "\(state.entries.count)件")
            }
        } accessory: {
            Button {
                searching.toggle()
                if searching {
                    searchFocused = true
                } else {
                    query = ""
                }
            } label: {
                Image(systemName: searching ? "xmark" : "magnifyingglass")
                    .font(.title3)
                    .foregroundStyle(Theme.ink)
                    .frame(width: 44, height: 44)
                    .background(Theme.card, in: .circle)
            }
            .accessibilityLabel(searching ? "検索をやめる" : "履歴を検索")
        }
    }

    // MARK: - 行

    private func row(_ entry: HistoryEntry) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            EntryText(entry: entry)
                .contentShape(.rect)
                .onTapGesture { expanded = expanded == entry.id ? nil : entry.id }
                .accessibilityAddTraits(.isButton)
                .accessibilityHint(expanded == entry.id ? "閉じます" : "認識結果と操作を出します")
            if expanded == entry.id {
                if let raw = entry.raw {
                    Text("認識結果: \(raw)")
                        .font(Theme.font(.footnote))
                        .foregroundStyle(Theme.subtext)
                        .padding(.vertical, 9)
                        .padding(.horizontal, 12)
                        .overlay(alignment: .leading) { Theme.accent.frame(width: 3) }
                }
                HStack(spacing: 8) {
                    Button("コピー") { UIPasteboard.general.string = entry.text }
                        .buttonStyle(AccentButtonStyle(prominent: false))
                    ShareLink(item: entry.text) { Text("共有") }
                        .buttonStyle(AccentButtonStyle(prominent: false))
                    Button("削除") { delete(entry) }
                        .buttonStyle(AccentButtonStyle(prominent: false, textColor: Theme.danger))
                }
                .padding(.top, 10)
                .padding(.bottom, 12)
            }
        }
    }

    // MARK: - 空のとき

    @ViewBuilder
    private var emptyState: some View {
        if state.entries.isEmpty {
            ContentUnavailableView {
                Label {
                    Text("まだ履歴がありません").font(Theme.font(.title3, .bold))
                } icon: {
                    Image(systemName: "text.bubble")
                }
            } description: {
                Text(state.historyEnabled
                     ? "kakitori キーボードで話して入力すると、ここに残ります。"
                     : "設定の「入力した文を残す」がオフです。オンにすると、次の入力から残ります。")
                    .font(Theme.font(.subheadline))
            }
            .foregroundStyle(Theme.ink)
        } else if filtered.isEmpty {
            ContentUnavailableView.search(text: query)
        }
    }

    // MARK: - 絞り込み

    private var filtered: [HistoryEntry] {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return state.entries }
        return state.entries.filter { $0.text.localizedCaseInsensitiveContains(words) || ($0.raw?.localizedCaseInsensitiveContains(words) ?? false) }
    }

    private func groupedByDay(_ entries: [HistoryEntry]) -> [DayGroup] {
        let calendar = Calendar.current
        var groups: [DayGroup] = []
        for entry in entries {
            let day = calendar.startOfDay(for: entry.date)
            if groups.last?.day == day {
                groups[groups.count - 1].entries.append(entry)
            } else {
                groups.append(DayGroup(day: day, entries: [entry]))
            }
        }
        return groups
    }

    private func delete(_ entry: HistoryEntry) {
        if expanded == entry.id { expanded = nil }
        state.delete(entry)
    }
}

private struct DayGroup: Identifiable {
    let day: Date
    var entries: [HistoryEntry]
    var id: Date { day }
}
