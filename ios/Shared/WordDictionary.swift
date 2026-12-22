import Foundation

/// 単語帳の 1 語
struct DictionaryWord: Codable, Identifiable, Hashable {
    var id = UUID()
    /// 入力したい表記
    var word: String
    /// 聞き取られ方。認識結果にこの表記が出たら `word` に置き換える
    var aliases: [String] = []
}

/// よく使う単語の登録。本体アプリが書き、キーボードが読む。
///
/// 端末の認識（SpeechTranscriber）は単語の一覧を受け付けないため、確定した認識結果を後から直す。
/// 単語は個人的な内容を含みうるので、ログには書かない。
enum WordDictionary {
    static let limit = 100
    /// 短い表記は無関係な語の一部まで置き換えるので、この長さ未満の聞き取られ方は使わない
    static let minimumAliasLength = 2
    /// 履歴に出た回数と手で打った回数の合計がこれ以上の語を候補にする
    private static let candidateThreshold = 3
    private static let candidateLimit = 10

    private static let wordsKey = "dictionaryWords"
    private static let dismissedKey = "dictionaryDismissed"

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

    /// 「出さない」にした候補
    static var dismissed: [String] {
        get { AppGroup.defaults?.stringArray(forKey: dismissedKey) ?? [] }
        set { AppGroup.defaults?.set(newValue, forKey: dismissedKey) }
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

    /// 入力した文に何度も出る語と手で何度も打った語（`typed`）のうち、まだ登録も「出さない」もしていないもの。多い順
    static func candidates(from texts: [String], typed: [String: Int], words: [DictionaryWord],
                           dismissed: [String]) -> [String] {
        let known = Set((words.flatMap { [$0.word] + $0.aliases } + dismissed).map { $0.lowercased() })
        var counts = typed
        for text in texts {
            let range = NSRange(text.startIndex..., in: text)
            for match in candidatePattern.matches(in: text, range: range) {
                guard let found = Range(match.range, in: text) else { continue }
                counts[String(text[found]), default: 0] += 1
            }
        }
        return counts
            .filter { $0.value >= candidateThreshold && !known.contains($0.key.lowercased()) }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(candidateLimit)
            .map(\.key)
    }
}
