import UIKit

/// 英字の面の予測と打ち間違いの直し（#357）。iOS の `UITextChecker` を使い、端末内だけで動く。
/// `UITextChecker` はメインでしか呼べないので、呼ぶ側が打鍵の合間に調べる
@MainActor
final class EnglishPredictor {
    /// 先に出す自分の語（単語帳の英字の語と、よく打った英字の語）
    struct OwnWords {
        var words: [String] = []

        /// ファイルを読むので、打鍵のたびではなく面を出すときに読み直す
        static func load() -> OwnWords {
            let typed = TypedWords.counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
            var seen = Set<String>()
            return OwnWords(words: (WordDictionary.allWords.map(\.word) + typed)
                .filter { $0.allSatisfy(\.isASCII) && seen.insert($0.lowercased()).inserted })
        }
    }

    private static let language = "en_US"
    private static let maximumLength = 30
    private static let limit = 12
    private static let ownLimit = 2

    private let checker = UITextChecker()

    /// カーソルの直前にある打ちかけの英単語。語の途中にカーソルがあるときや、
    /// 数字やアドレスの続きに見えるときは nil
    static func partialWord(before: String, after: String) -> String? {
        if let next = after.first, isLetter(next) { return nil }
        var word = Substring(before.reversed().prefix { isLetter($0) || isApostrophe($0) }.reversed())
        let previous = before.dropLast(word.count).last
        if let previous, previous.isNumber || "@._/".contains(previous) { return nil }
        word = word.drop(while: isApostrophe)
        return word.isEmpty || word.count > maximumLength ? nil : String(word)
    }

    /// `word` の続きと直し。`word` そのものは含めない
    func predictions(for word: String, own: OwnWords) -> [String] {
        let query = word.replacingOccurrences(of: "’", with: "'")
        let lowercased = query.lowercased()
        let range = NSRange(location: 0, length: query.utf16.count)
        let completions = checker.completions(forPartialWordRange: range, in: query, language: Self.language) ?? []
        let misspelled = checker.rangeOfMisspelledWord(
            in: query, range: range, startingAt: 0, wrap: false, language: Self.language).location != NSNotFound
        var guesses = misspelled
            ? checker.guesses(forWordRange: range, in: query, language: Self.language) ?? [] : []

        // 「dont」→「don't」「im」→「I'm」は、続きの候補より先に出す
        let apostrophes = guesses.filter {
            $0.contains("'") && $0.lowercased().filter { $0 != "'" } == lowercased
        }
        guesses.removeAll(where: apostrophes.contains)
        // 続きが少ないつづりは打ち間違いのことが多いので、直しと交互に出す
        let others = completions.count < 5
            ? Self.interleaved(guesses, completions) : completions + guesses

        let mine = word.count < 2 ? [] : Array(own.words.filter {
            $0.lowercased().hasPrefix(lowercased)
        }.prefix(Self.ownLimit))
        var seen: Set<String> = [word, query]
        // 自分の語は、登録した大文字・小文字のまま出す
        return Array((mine + (apostrophes + others).map { Self.matchingCase($0, of: word) })
            .filter { seen.insert($0).inserted }
            .prefix(Self.limit))
    }

    private static func interleaved(_ first: [String], _ second: [String]) -> [String] {
        (0..<max(first.count, second.count)).flatMap { index in
            [first, second].compactMap { index < $0.count ? $0[index] : nil }
        }
    }

    /// 大文字で打ち始めた語は大文字で始め、すべて大文字なら候補もそろえる
    private static func matchingCase(_ candidate: String, of word: String) -> String {
        guard word.first?.isUppercase == true else { return candidate }
        if word.count > 1, !word.contains(where: \.isLowercase) { return candidate.uppercased() }
        return candidate.prefix(1).uppercased() + candidate.dropFirst()
    }

    private static func isLetter(_ character: Character) -> Bool {
        character.isASCII && character.isLetter
    }

    private static func isApostrophe(_ character: Character) -> Bool {
        character == "'" || character == "’"
    }
}
