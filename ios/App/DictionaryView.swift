import SwiftUI

/// 単語帳。履歴によく出る固有名詞は自動で登録し、間違っているものを消してもらう。キーボードが認識結果を直すのに使う
struct DictionaryView: View {
    @Environment(AppState.self) private var state
    /// 追加・編集している単語
    @State private var editing: DictionaryWord?

    private var isFull: Bool { state.words.count >= WordDictionary.limit }

    var body: some View {
        List {
            Section {
                ForEach(state.autoWords, id: \.self) { word in
                    HStack(spacing: 8) {
                        Button { editing = DictionaryWord(word: word) } label: { rowLabel(word) }
                            .buttonStyle(.plain)
                            .disabled(isFull)
                            .accessibilityHint("編集します")
                        Button("削除") { state.dismissWord(word) }
                            .buttonStyle(AccentButtonStyle(prominent: false))
                            .accessibilityLabel("\(word)を削除")
                    }
                }
                if state.autoWords.isEmpty {
                    Text("まだありません").foregroundStyle(Theme.subtext)
                }
            } header: {
                Text("自動で登録した単語（\(state.autoWords.count)）").font(Theme.font(.footnote))
            } footer: {
                Text("話して入力した文の履歴に何度も出る、カタカナ語と英字の固有名詞です。整形がオンのとき、このアプリを開くと、よく出る語を Anthropic の API へ送って固有名詞かを判定します（ホームの案内を確認した後）。整形がオフか API キーが未設定の間は判定しないため、新しい単語は自動では増えません。漢字の固有名詞は自分で登録してください。間違っているものは削除してください。削除した単語は自動では登録しません。履歴から消えた単語は外れます。").font(Theme.font(.footnote))
            }
            .listRowBackground(Theme.card)

            Section {
                ForEach(state.words) { entry in
                    Button { editing = entry } label: { rowLabel(entry.word, aliases: entry.aliases) }
                        .buttonStyle(.plain)
                        .swipeActions {
                            Button("削除", role: .destructive) { state.deleteWord(entry) }
                        }
                }
                Button("単語を追加") { editing = DictionaryWord(word: "") }
                    .disabled(isFull)
            } header: {
                Text("自分で登録した単語（\(state.words.count)/\(WordDictionary.limit)）").font(Theme.font(.footnote))
            } footer: {
                Text("自動で登録した単語を編集すると、こちらに移ります。").font(Theme.font(.footnote))
            }
            .listRowBackground(Theme.card)

            if !state.candidates.isEmpty {
                Section {
                    ForEach(state.candidates, id: \.self) { word in
                        HStack(spacing: 8) {
                            Text(word).foregroundStyle(Theme.ink)
                            Spacer(minLength: 8)
                            Button("登録") { state.saveWord(DictionaryWord(word: word)) }
                                .buttonStyle(AccentButtonStyle())
                                .disabled(isFull)
                                .accessibilityLabel("\(word)を登録")
                            Button("出さない") { state.dismissWord(word) }
                                .buttonStyle(AccentButtonStyle(prominent: false))
                                .accessibilityLabel("\(word)を候補に出さない")
                        }
                    }
                } header: {
                    Text("手で打った語の候補").font(Theme.font(.footnote))
                } footer: {
                    Text("手で何度も打った語です。登録すると整形のときに外部へ送るため、自動では登録しません。").font(Theme.font(.footnote))
                }
                .listRowBackground(Theme.card)
            }

            if !state.dismissedWords.isEmpty {
                Section {
                    DisclosureGroup("削除した単語（\(state.dismissedWords.count)）") {
                        ForEach(state.dismissedWords, id: \.self) { word in
                            HStack(spacing: 8) {
                                Text(word).foregroundStyle(Theme.ink)
                                Spacer(minLength: 8)
                                Button("戻す") { state.restoreWord(word) }
                                    .buttonStyle(AccentButtonStyle(prominent: false))
                                    .accessibilityLabel("\(word)を戻す")
                            }
                        }
                    }
                } footer: {
                    Text("戻した単語は、何度も使っていれば自動の登録か候補にまた出ます。").font(Theme.font(.footnote))
                }
                .listRowBackground(Theme.card)
            }

            Section {
            } footer: {
                Text("次の音声入力から反映します。「聞き取られ方」を書いた単語は端末内で置き換えます。書いていない単語が反映されるのは整形がオンのときだけで、そのときは自動で登録した単語も含めた一覧を Anthropic の API へ送ります。").font(Theme.font(.footnote))
            }
        }
        .tint(Theme.tint)
        .themedSubpage("単語帳")
        .onAppear { state.refreshDictionary() }
        .sheet(item: $editing) { WordEditor(original: $0) }
    }

    private func rowLabel(_ word: String, aliases: [String] = []) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(word).foregroundStyle(Theme.ink)
            if !aliases.isEmpty {
                Text("聞き取られ方: \(aliases.joined(separator: "、"))")
                    .font(Theme.font(.footnote))
                    .foregroundStyle(Theme.subtext)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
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
                Section {
                    TextField("入力したい表記", text: $word)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if isDuplicate {
                        Text("この単語は登録済みです").foregroundStyle(Theme.danger)
                    }
                } header: {
                    Text("単語").font(Theme.font(.footnote))
                }
                .listRowBackground(Theme.card)
                Section {
                    TextField("任意", text: $aliases)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("聞き取られ方").font(Theme.font(.footnote))
                } footer: {
                    Text("いつも違う表記で入るときに、その表記を書くと単語に置き換えます。\(WordDictionary.minimumAliasLength)文字以上。複数は「、」で区切ります。").font(Theme.font(.footnote))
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
        state.saveWord(DictionaryWord(id: original.id, word: trimmedWord, aliases: list),
                       replacing: original.word)
        dismiss()
    }
}
