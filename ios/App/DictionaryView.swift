import SwiftUI

/// 単語帳。よく使う単語を登録すると、キーボードが認識結果を直すのに使う
struct DictionaryView: View {
    @Environment(AppState.self) private var state
    /// 追加・編集している単語
    @State private var editing: DictionaryWord?

    private var isFull: Bool { state.words.count >= WordDictionary.limit }

    var body: some View {
        List {
            Section {
                ForEach(state.words) { entry in
                    Button {
                        editing = entry
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.word).foregroundStyle(Theme.ink)
                            if !entry.aliases.isEmpty {
                                Text("聞き取られ方: \(entry.aliases.joined(separator: "、"))")
                                    .font(.footnote)
                                    .foregroundStyle(Theme.subtext)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .swipeActions {
                        Button("削除", role: .destructive) { state.deleteWord(entry) }
                    }
                }
                Button("単語を追加") { editing = DictionaryWord(word: "") }
                    .disabled(isFull)
            } header: {
                Text("単語（\(state.words.count)/\(WordDictionary.limit)）")
            } footer: {
                Text("次の音声入力から反映します。「聞き取られ方」を書いた単語は端末内で置き換えます。書いていない単語が反映されるのは整形がオンのときだけで、そのときは単語の一覧も Anthropic の API へ送ります。")
            }
            .listRowBackground(Theme.card)

            if !state.candidates.isEmpty || !state.dismissedWords.isEmpty {
                Section {
                    ForEach(state.candidates, id: \.self) { word in
                        HStack(spacing: 8) {
                            Text(word).foregroundStyle(Theme.ink)
                            Spacer(minLength: 8)
                            Button("登録") { state.saveWord(DictionaryWord(word: word)) }
                                .buttonStyle(AccentButtonStyle())
                                .disabled(isFull)
                                .accessibilityLabel("\(word)を登録")
                            Button("出さない") { state.dismissCandidate(word) }
                                .buttonStyle(AccentButtonStyle(prominent: false))
                                .accessibilityLabel("\(word)を候補に出さない")
                        }
                    }
                    if !state.dismissedWords.isEmpty {
                        Button("「出さない」にした\(state.dismissedWords.count)語を戻す") { state.restoreCandidates() }
                    }
                } header: {
                    Text("候補")
                } footer: {
                    Text("履歴に何度も出るカタカナ語と英字の語、手で何度も打った漢字・カタカナ・英字の語です。")
                }
                .listRowBackground(Theme.card)
            }
        }
        .tint(Theme.tint)
        .themedSubpage("単語帳")
        .onAppear { state.refreshDictionary() }
        .sheet(item: $editing) { WordEditor(original: $0) }
    }
}

private struct WordEditor: View {
    let original: DictionaryWord

    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var word: String
    @State private var aliases: String

    init(original: DictionaryWord) {
        self.original = original
        _word = State(initialValue: original.word)
        _aliases = State(initialValue: original.aliases.joined(separator: "、"))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("単語") {
                    TextField("入力したい表記", text: $word)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if isDuplicate {
                        Text("この単語は登録済みです").foregroundStyle(Theme.danger)
                    }
                }
                .listRowBackground(Theme.card)
                Section {
                    TextField("任意", text: $aliases)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("聞き取られ方")
                } footer: {
                    Text("いつも違う表記で入るときに、その表記を書くと単語に置き換えます。\(WordDictionary.minimumAliasLength)文字以上。複数は「、」で区切ります。")
                }
                .listRowBackground(Theme.card)
            }
            .tint(Theme.tint)
            .themedSubpage(original.word.isEmpty ? "単語を追加" : "単語を編集")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(trimmedWord.isEmpty || isDuplicate)
                }
            }
        }
    }

    private var trimmedWord: String { word.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var isDuplicate: Bool {
        state.words.contains { $0.id != original.id && $0.word == trimmedWord }
    }

    private func save() {
        let list = aliases
            .split(whereSeparator: { "、,，\n".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= WordDictionary.minimumAliasLength && $0 != trimmedWord }
        state.saveWord(DictionaryWord(id: original.id, word: trimmedWord, aliases: list))
        dismiss()
    }
}
