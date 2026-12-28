import SwiftUI

/// 単語帳。キーボードだけで使う登録（読み→文字）と、認識結果を直すのに使う単語を持つ。
/// 履歴によく出る固有名詞は自動で登録し、間違っているものを消してもらう
struct DictionaryView: View {
    @Environment(AppState.self) private var state
    /// 追加・編集している単語
    @State private var editing: DictionaryWord?
    /// 追加・編集しているキーボードの登録
    @State private var editingEntry: KeyboardEntry?

    private var isFull: Bool { state.words.count >= WordDictionary.limit }

    var body: some View {
        List {
            Section {
                ForEach(state.keyboardEntries) { entry in
                    Button { editingEntry = entry } label: { rowLabel(entry.text, reading: entry.reading) }
                        .buttonStyle(.plain)
                        .swipeActions {
                            Button("削除", role: .destructive) { state.deleteKeyboardEntry(entry) }
                        }
                }
                Button("登録を追加") { editingEntry = KeyboardEntry(reading: "", text: "") }
                    .disabled(state.keyboardEntries.count >= WordDictionary.keyboardEntryLimit)
            } header: {
                Text("キーボードの登録（\(state.keyboardEntries.count)/\(WordDictionary.keyboardEntryLimit)）").font(Theme.font(.footnote))
            } footer: {
                Text("中黒やメールアドレスなど、よく打つ文字を登録します。かなキーボードで読みを打つと、候補の先頭に出ます。この一覧は iPhone の中だけで使い、外部へは送りません。音声入力の置き換えにも使いません。").font(Theme.font(.footnote))
            }
            .listRowBackground(Theme.card)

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
                Text("話して入力した文の履歴に何度も出る、カタカナ語と英字の固有名詞です。整形がオンのとき、このアプリを開くと、よく出る語を 「AI」で選んだ提供元（Anthropic か OpenAI）の API へ送って固有名詞かを判定します（ホームの案内を確認した後）。整形がオフか AI の準備（API キーか ChatGPT のログイン）ができていない間は判定しないため、新しい単語は自動では増えません。漢字の固有名詞は自分で登録してください。間違っているものは削除してください。削除した単語は自動では登録しません。履歴から消えた単語は外れます。").font(Theme.font(.footnote))
            }
            .listRowBackground(Theme.card)

            Section {
                ForEach(state.words) { entry in
                    Button { editing = entry } label: {
                        rowLabel(entry.word, reading: entry.reading, aliases: entry.aliases)
                    }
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
                Text("単語は次の音声入力から反映します。読みを付けた単語は、かなキーボードの候補にも出ます。「聞き取られ方」を書いた単語は端末内で置き換えます。書いていない単語が反映されるのは整形がオンのときだけで、そのときは自動で登録した単語も含めた一覧を 「AI」で選んだ提供元（Anthropic か OpenAI）の API へ送ります。").font(Theme.font(.footnote))
            }
        }
        .tint(Theme.tint)
        .themedSubpage("単語帳")
        .onAppear { state.refreshDictionary() }
        .sheet(item: $editing) { WordEditor(original: $0) }
        .sheet(item: $editingEntry) { KeyboardEntryEditor(original: $0) }
    }

    private func rowLabel(_ word: String, reading: String? = nil, aliases: [String] = []) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(word).foregroundStyle(Theme.ink)
            if let reading {
                Text("読み: \(reading)")
                    .font(Theme.font(.footnote))
                    .foregroundStyle(Theme.subtext)
            }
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
    @State private var reading: String

    init(original: DictionaryWord) {
        self.original = original
        _word = State(initialValue: original.word)
        _aliases = State(initialValue: original.aliases.joined(separator: "、"))
        _reading = State(initialValue: original.reading ?? "")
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
                ReadingSection(reading: $reading,
                               note: "任意。書くと、かなキーボードでこの読みを打ったときにも候補に出ます。")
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
                        .disabled(trimmedWord.isEmpty || isDuplicate
                                  || !WordDictionary.isTypableReading(normalizedReading))
                }
            }
        }
    }

    private var trimmedWord: String { word.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var normalizedReading: String { WordDictionary.normalizedReading(reading) }

    private var isDuplicate: Bool {
        state.words.contains { $0.id != original.id && $0.word == trimmedWord }
    }

    private func save() {
        let list = aliases
            .split(whereSeparator: { "、,，\n".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= WordDictionary.minimumAliasLength && $0 != trimmedWord }
        state.saveWord(DictionaryWord(id: original.id, word: trimmedWord, aliases: list,
                                      reading: normalizedReading.isEmpty ? nil : normalizedReading),
                       replacing: original.word)
        dismiss()
    }
}

/// 読みの入力欄。かなキーボードで打てない読みは理由を出す
private struct ReadingSection: View {
    @Binding var reading: String
    let note: String

    var body: some View {
        Section {
            TextField("ひらがな", text: $reading)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !WordDictionary.isTypableReading(WordDictionary.normalizedReading(reading)) {
                Text("読みは、かなキーボードで打てる文字（ひらがな・ー・句読点など）で書いてください")
                    .font(Theme.font(.footnote))
                    .foregroundStyle(Theme.danger)
            }
        } header: {
            Text("読み").font(Theme.font(.footnote))
        } footer: {
            Text(note).font(Theme.font(.footnote))
        }
        .listRowBackground(Theme.card)
    }
}

private struct KeyboardEntryEditor: View {
    let original: KeyboardEntry

    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var reading: String

    init(original: KeyboardEntry) {
        self.original = original
        _text = State(initialValue: original.text)
        _reading = State(initialValue: original.reading)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("例: • やメールアドレス", text: $text)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if isDuplicate {
                        Text("この読みと文字は登録済みです").foregroundStyle(Theme.danger)
                    }
                } header: {
                    Text("入力する文字").font(Theme.font(.footnote))
                }
                .listRowBackground(Theme.card)
                ReadingSection(reading: $reading, note: "かなキーボードでこの読みを打つと、候補に出ます。")
            }
            .tint(Theme.tint)
            .themedSubpage(original.text.isEmpty ? "登録を追加" : "登録を編集")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(trimmedText.isEmpty || normalizedReading.isEmpty || isDuplicate
                                  || !WordDictionary.isTypableReading(normalizedReading))
                }
            }
        }
    }

    private var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var normalizedReading: String { WordDictionary.normalizedReading(reading) }

    private var isDuplicate: Bool {
        state.keyboardEntries.contains {
            $0.id != original.id && $0.text == trimmedText && $0.reading == normalizedReading
        }
    }

    private func save() {
        state.saveKeyboardEntry(KeyboardEntry(id: original.id, reading: normalizedReading, text: trimmedText))
        dismiss()
    }
}
