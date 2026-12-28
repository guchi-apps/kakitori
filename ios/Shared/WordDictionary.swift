import Foundation

/// 単語帳の 1 語
struct DictionaryWord: Codable, Identifiable, Hashable {
    var id = UUID()
    /// 入力したい表記
    var word: String
    /// 聞き取られ方。認識結果にこの表記が出たら `word` に置き換える
    var aliases: [String] = []
    /// かなキーボードでこの読みを打つと候補に出す。保存済みの単語には無いので省略できる
    var reading: String?
}

/// キーボードだけで使う登録（中黒やメールアドレスなど）。音声の置き換えにも整形にも使わず、外部へ送らない
struct KeyboardEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var reading: String
    var text: String
}

/// よく使う単語の登録。履歴から自動で登録した語（`autoWords`）と、自分で登録・編集した語（`words`）を持つ。
/// 自動で登録するのは固有名詞と判定した語だけ（#212）。
/// `words`・`keyboardEntries`・`dismissed` と判定の結果は本体アプリだけが書く。`autoWords` は履歴から求め直せる一覧で、キーボードと本体アプリが書く。
///
/// 端末の認識（SpeechTranscriber）は単語の一覧を受け付けないため、確定した認識結果を後から直す。
/// 単語は個人的な内容を含みうるので、ログには書かない。
enum WordDictionary {
    /// 自分で登録した語と自動で登録した語の合計の上限
    static let limit = 100
    /// 自動で登録する語の上限。整形のたびに一覧を送るので、増えすぎないようにする
    private static let autoLimit = 50
    /// 短い表記は無関係な語の一部まで置き換えるので、この長さ未満の聞き取られ方は使わない
    static let minimumAliasLength = 2
    /// 履歴に出た回数がこれ以上の語を自動で登録し、手で打った回数との合計がこれ以上の語を候補にする
    private static let candidateThreshold = 3
    private static let candidateLimit = 10
    /// 1回の判定で送る語の上限。残りは次の回に送る
    private static let judgeLimit = 100

    static let keyboardEntryLimit = 100

    private static let wordsKey = "dictionaryWords"
    private static let keyboardEntriesKey = "keyboardEntries"
    private static let dismissedKey = "dictionaryDismissed"
    private static let autoWordsKey = "dictionaryAutoWords"
    private static let verdictsKey = "dictionaryProperNouns"

    /// 自分で登録・編集した語
    static var words: [DictionaryWord] {
        get {
            guard let data = AppGroup.defaults?.data(forKey: wordsKey) else { return [] }
            return (try? JSONDecoder().decode([DictionaryWord].self, from: data)) ?? []
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            AppGroup.defaults?.set(data, forKey: wordsKey)
        }
    }

    /// キーボードだけで使う登録
    static var keyboardEntries: [KeyboardEntry] {
        get {
            guard let data = AppGroup.defaults?.data(forKey: keyboardEntriesKey) else { return [] }
            return (try? JSONDecoder().decode([KeyboardEntry].self, from: data)) ?? []
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            AppGroup.defaults?.set(data, forKey: keyboardEntriesKey)
        }
    }

    /// 単語帳から消した語と「出さない」にした候補。自動では登録せず、候補にも出さない
    static var dismissed: [String] {
        get { AppGroup.defaults?.stringArray(forKey: dismissedKey) ?? [] }
        set { AppGroup.defaults?.set(newValue, forKey: dismissedKey) }
    }

    /// 自動で登録した語（よく使う順）。
    /// キーボードと本体アプリの書き込みが重なっても消した語が戻らないよう、読むときにも除く
    static var autoWords: [String] {
        let known = knownWords(words, dismissed: dismissed)
        return (AppGroup.defaults?.stringArray(forKey: autoWordsKey) ?? [])
            .filter { !known.contains($0.lowercased()) }
    }

    /// 整形の指示に渡す語。`apply` には渡さない（聞き取られ方の無い長い語が、短い語の置き換えを止めてしまうため）
    static var allWords: [DictionaryWord] {
        words + autoWords.map { DictionaryWord(word: $0) }
    }

    // MARK: - 読み

    /// 前後の空白を除き、カタカナはひらがなにそろえる
    static func normalizedReading(_ reading: String) -> String {
        let trimmed = reading.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.applyingTransform(.hiraganaToKatakana, reverse: true) ?? trimmed
    }

    /// かなキーボードで打てる読みか。かなのキー（`FlickKey.kana`）の文字と、小書き・濁点の切り替え先だけ
    static func isTypableReading(_ reading: String) -> Bool {
        reading.allSatisfy { ("ぁ"..."ゖ").contains($0) || "ー〜「」、。？！…".contains($0) }
    }

    /// 読みごとの、候補に出す文字。キーボードだけの登録を先に、次に読みを付けた単語を並べる
    static func textsByReading() -> [String: [String]] {
        let pairs = keyboardEntries.map { ($0.reading, $0.text) }
            + words.compactMap { entry in entry.reading.map { ($0, entry.word) } }
        var result: [String: [String]] = [:]
        for (reading, text) in pairs where result[reading]?.contains(text) != true {
            result[reading, default: []].append(text)
        }
        return result
    }

    // MARK: - 呼び出し

    /// かな面のキーから一覧で呼び出す文字（#261）。キーボードだけの登録を先に、次に自分で登録した単語を並べる。
    /// 自動で登録した語は数が多くなるので出さない
    static func recallTexts() -> [String] {
        var seen = Set<String>()
        return (keyboardEntries.map(\.text) + words.map(\.word)).filter { seen.insert($0).inserted }
    }

    // MARK: - 固有名詞の判定

    /// 判定した語（小文字）と、固有名詞かどうか
    private static var verdicts: [String: Bool] {
        get { AppGroup.defaults?.dictionary(forKey: verdictsKey) as? [String: Bool] ?? [:] }
        set { AppGroup.defaults?.set(newValue, forKey: verdictsKey) }
    }

    /// 履歴に何度も出る語のうち、まだ判定していないもの。多い順
    static func unjudgedWords(in texts: [String]) -> [String] {
        let verdicts = verdicts
        let found = frequent(counts(in: texts), excluding: knownWords(words, dismissed: dismissed))
            .filter { verdicts[$0.lowercased()] == nil }
        return Array(found.prefix(judgeLimit))
    }

    /// `judged` の判定を覚える。履歴に無くなった語の分は残さない
    static func recordVerdicts(_ judged: [String], proper: [String], history texts: [String]) {
        let proper = Set(proper.map { $0.lowercased() })
        var all = verdicts
        for word in judged.map({ $0.lowercased() }) {
            all[word] = proper.contains(word)
        }
        let used = Set(counts(in: texts).keys.map { $0.lowercased() })
        verdicts = all.filter { used.contains($0.key) }
    }

    static func deleteVerdicts() {
        AppGroup.defaults?.removeObject(forKey: verdictsKey)
    }

    // MARK: - 自動の登録

    /// 履歴の文に何度も出る固有名詞で、自動の登録を作り直す。履歴から消えた語や使わなくなった語は外れる。
    /// 判定していない語は新しく登録しないが、登録済みなら判定が出るまで残す
    static func refreshAutoWords(from texts: [String]) {
        let words = words
        let known = knownWords(words, dismissed: dismissed)
        let room = max(0, min(autoLimit, limit - words.count))
        let verdicts = verdicts
        let registered = Set((AppGroup.defaults?.stringArray(forKey: autoWordsKey) ?? []).map { $0.lowercased() })
        let found = frequent(counts(in: texts), excluding: known)
            .filter { verdicts[$0.lowercased()] ?? registered.contains($0.lowercased()) }
            .prefix(room)
        AppGroup.defaults?.set(Array(found), forKey: autoWordsKey)
    }

    // MARK: - 置き換え

    /// 聞き取られ方を登録した単語に置き換える。
    ///
    /// 先頭から 1 回だけ走査し、長い表記を優先する。置き換えた後の文字は見直さない。
    /// 登録した単語そのものに一致した箇所は変えないので、単語の一部を聞き取られ方にしても二重にならない
    static func apply(_ text: String, words: [DictionaryWord]) -> String {
        var rules: [(pattern: String, replacement: String?)] = []
        for entry in words {
            rules.append((entry.word, nil))
            for alias in entry.aliases where alias.count >= minimumAliasLength {
                rules.append((alias, entry.word))
            }
        }
        // 同じ長さなら、登録した単語そのもの（置き換えない）を先にする
        rules.sort {
            $0.pattern.count != $1.pattern.count
                ? $0.pattern.count > $1.pattern.count
                : $0.replacement == nil && $1.replacement != nil
        }

        var result = ""
        var index = text.startIndex
        scan: while index < text.endIndex {
            for rule in rules {
                // 単語そのものは大文字・小文字まで同じときだけ残す（聞き取られ方 "ai" → "AI" を効かせる）
                let options: String.CompareOptions = rule.replacement == nil ? .anchored : [.anchored, .caseInsensitive]
                guard let range = text.range(of: rule.pattern, options: options, range: index..<text.endIndex),
                      !range.isEmpty, isWholeWord(range, in: text) else { continue }
                result += rule.replacement ?? String(text[range])
                index = range.upperBound
                continue scan
            }
            result.append(text[index])
            index = text.index(after: index)
        }
        return result
    }

    /// 英数字で始まる・終わる表記は、英単語の途中には一致させない（"ai" が "rain" に当たらないように）
    private static func isWholeWord(_ range: Range<String.Index>, in text: String) -> Bool {
        func isASCIIWord(_ character: Character) -> Bool {
            character.isASCII && (character.isLetter || character.isNumber)
        }
        if range.lowerBound > text.startIndex, isASCIIWord(text[range.lowerBound]),
           isASCIIWord(text[text.index(before: range.lowerBound)]) {
            return false
        }
        if range.upperBound < text.endIndex, isASCIIWord(text[text.index(before: range.upperBound)]),
           isASCIIWord(text[range.upperBound]) {
            return false
        }
        return true
    }

    // MARK: - 候補

    /// 3 文字以上のカタカナ語か、2 文字以上の英字で始まる語
    private static let candidatePattern = try! NSRegularExpression(
        pattern: "[ァ-ヴ][ァ-ヴー]{2,}|[A-Za-z][A-Za-z0-9+#.-]*[A-Za-z0-9+#]")

    /// 手で打った語（`typed`）のうち、何度も使っていて、まだ登録も「出さない」もしていないもの。多い順。
    /// 一般の言葉と判定済みの語は出さない（手で打った語を判定のために送ることはしない）
    ///
    /// 登録した語は整形のときに外部へ送る。手で打った語は送らない約束なので、自動では登録せず候補にとどめる
    static func candidates(from texts: [String], typed: [String: Int], words: [DictionaryWord],
                           autoWords: [String], dismissed: [String]) -> [String] {
        let common = verdicts.filter { !$0.value }.map(\.key)
        let known = knownWords(words, dismissed: dismissed + autoWords + common)
        let counts = counts(in: texts).merging(typed, uniquingKeysWith: +).filter { typed[$0.key] != nil }
        return Array(frequent(counts, excluding: known).prefix(candidateLimit))
    }

    /// 登録・削除の済んだ語（小文字にそろえる）
    private static func knownWords(_ words: [DictionaryWord], dismissed: [String]) -> Set<String> {
        Set((words.flatMap { [$0.word] + $0.aliases } + dismissed).map { $0.lowercased() })
    }

    private static func counts(in texts: [String]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for text in texts {
            let range = NSRange(text.startIndex..., in: text)
            for match in candidatePattern.matches(in: text, range: range) {
                guard let found = Range(match.range, in: text) else { continue }
                counts[String(text[found]), default: 0] += 1
            }
        }
        return counts
    }

    /// 何度も出る語を多い順に返す。大文字・小文字だけが違う語は、多いほうだけにする
    private static func frequent(_ counts: [String: Int], excluding known: Set<String>) -> [String] {
        var seen = known
        return counts
            .filter { $0.value >= candidateThreshold }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map(\.key)
            .filter { seen.insert($0.lowercased()).inserted }
    }
}
