import Foundation
import KanaKanjiConverterModuleWithDefaultDictionary

/// かなの打ち間違いを、端末内の辞書の点数だけで直す（#249）。読みを 1 か所だけ変えて変換し、点数が
/// 読みどおりの候補より一定以上高ければ、直した文とする。評価の CLI（`eval/kana`）も同じファイルを使う
enum KanaTypo {
    enum Kind: String, CaseIterable {
        /// 同じキーのフリックの向き違い
        case flick
        /// 濁点・半濁点・小書き
        case modifier
        /// 同じ文字の重複。どの 1 文字でも消せるようにすると、読みが短くなって点数が上がり、正しい文まで変わる
        case extra
        /// 隣り合う 2 文字の入れ替わり
        case swap
        /// 抜けた 1 文字
        case missing

        /// 読みどおりより点数がこれ以上高いときだけ直す。変え方で点数の動く幅が違うので、別々に決める
        /// （決め方は `eval/kana/README.md`）
        var margin: Float {
            switch self {
            case .flick: 10
            case .modifier, .missing: 4
            case .swap: 8
            case .extra: 14
            }
        }
    }

    /// 直す読みの長さ。短いと別の語になりやすく、長いと時間がかかる
    static let lengths = 4...30

    struct Edit {
        let reading: String
        let kind: Kind
    }

    private static let keys = ["あいうえお", "かきくけこ", "さしすせそ", "たちつてと", "なにぬねの",
                               "はひふへほ", "まみむめも", "やゆよ", "らりるれろ", "わをんー"]
    private static let modifiers = [
        "あぁ", "いぃ", "うぅゔ", "えぇ", "おぉ", "かが", "きぎ", "くぐ", "けげ", "こご",
        "さざ", "しじ", "すず", "せぜ", "そぞ", "ただ", "ちぢ", "つっづ", "てで", "とど",
        "はばぱ", "ひびぴ", "ふぶぷ", "へべぺ", "ほぼぽ", "やゃ", "ゆゅ", "よょ", "わゎ",
    ]
    private static let missing = "いうんっくしてたでえ"

    /// 読みを 1 か所だけ変えたもの。変える位置の順に並べる（前が同じ読みが続くと、変換の途中結果を使い回せる）
    static func edits(of reading: String) -> [Edit] {
        let text = Array(reading)
        var seen: Set<String> = [reading]
        var results: [Edit] = []
        func add(_ characters: [Character], _ kind: Kind) {
            let edited = String(characters)
            if seen.insert(edited).inserted { results.append(Edit(reading: edited, kind: kind)) }
        }
        for index in text.indices {
            let character = text[index]
            func replace(_ other: Character, _ kind: Kind) {
                var copy = text
                copy[index] = other
                add(copy, kind)
            }
            for other in modifiers.first(where: { $0.contains(character) }) ?? "" { replace(other, .modifier) }
            // 濁点や小書きの付いた文字は、元の文字のキーで向きを見る
            let base = modifiers.first { $0.contains(character) }?.first ?? character
            for other in keys.first(where: { $0.contains(base) }) ?? "" { replace(other, .flick) }
            if index > 0, text[index - 1] == character {
                var shorter = text
                shorter.remove(at: index)
                add(shorter, .extra)
            }
            if index + 1 < text.count {
                var swapped = text
                swapped.swapAt(index, index + 1)
                add(swapped, .swap)
            }
            for other in missing {
                var longer = text
                longer.insert(other, at: index + 1)
                add(longer, .missing)
            }
        }
        return results
    }

    /// 打った文は残さないので学習しない。前の文に合わせる変換は点数の付き方が違うので、ここでは使わない
    static let options: ConvertRequestOptions = {
        // 学習しないので書き込まないが、指定は必須
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return ConvertRequestOptions(
            N_best: 10,
            // 指定しないと iOS だけオンになり、濁点を足した読みの点数と比べて、正しい文まで直してしまう（#358）
            needTypoCorrection: false,
            requireJapanesePrediction: true,
            requireEnglishPrediction: false,
            keyboardLanguage: .ja_JP,
            learningType: .nothing,
            memoryDirectoryURL: directory,
            sharedContainerURL: directory,
            textReplacer: .empty,
            specialCandidateProviders: nil,
            metadata: .init(versionString: "kakitori")
        )
    }()

    /// 読み 1 つ分の探索。`advance` 1 回で変換は 1 回だけにして、呼ぶ側が打鍵の合間に進められるようにする
    struct Search {
        private let reading: String
        private var ownValue: Float?
        private var remaining: ArraySlice<Edit> = []
        /// 直した文。しきい値を超えたもののうち、超えた分が一番大きいもの
        private(set) var best: Candidate?
        private var bestScore: Float = 0

        init(reading: String) {
            self.reading = reading
        }

        /// 変換器はこの探索にだけ使う（途中結果を使い回すので、ほかの変換を混ぜない）。終わったら false
        mutating func advance(with converter: KanaKanjiConverter) -> Bool {
            guard let ownValue else {
                converter.stopComposition()
                // 読みどおりの候補が無ければ、比べられないので直さない
                guard let own = convert(reading, with: converter) else { return false }
                self.ownValue = Float(own.value)
                remaining = edits(of: reading)[...]
                return !remaining.isEmpty
            }
            guard let edit = remaining.popFirst() else { return false }
            if let candidate = convert(edit.reading, with: converter) {
                let score = Float(candidate.value) - ownValue - edit.kind.margin
                if score > bestScore {
                    best = candidate
                    bestScore = score
                }
            }
            return !remaining.isEmpty
        }

        /// 読み全体に対応する、一番の候補
        private func convert(_ reading: String, with converter: KanaKanjiConverter) -> Candidate? {
            var composing = ComposingText()
            composing.insertAtCursorPosition(reading, inputStyle: .direct)
            let length = reading.count
            return converter.requestCandidates(composing, options: KanaTypo.options).mainResults
                .first { $0.rubyCount == length }
        }
    }
}
