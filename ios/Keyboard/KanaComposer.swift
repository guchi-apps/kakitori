import Foundation
import KanaKanjiConverterModuleWithDefaultDictionary

/// 変換候補の 1 つ
struct KanaCandidate {
    let text: String
    /// 変換の結果。単語帳に登録した文字（読み全体を置き換える）は nil
    let converted: Candidate?
}

/// 入力中の読みと変換候補。入力欄への反映は `KeyboardViewController` が行う。
/// 変換は端末内だけで行い、学習はしない（打った文をどこにも残さない）
@MainActor
final class KanaComposer {
    private var composing = ComposingText()
    private(set) var candidates: [KanaCandidate] = []
    /// 「次候補」で選んでいる候補
    private(set) var selected: Int?
    /// 辞書を読み込むとメモリを使うので、かなを最初に打つまで作らない
    private var converter: KanaKanjiConverter?
    /// 単語帳に登録した読みと文字。打ち始めるたびに読み直す（本体アプリでの変更を反映する）
    private var registered: [String: [String]] = [:]

    var isEmpty: Bool { composing.isEmpty }
    var reading: String { composing.convertTarget }

    /// 入力欄に下線付きで出す文字列
    var display: String {
        guard let selected, candidates.indices.contains(selected) else { return reading }
        let candidate = candidates[selected]
        guard let converted = candidate.converted else { return candidate.text }
        return candidate.text + remainder(after: converted).convertTarget
    }

    func append(_ text: String) {
        if composing.isEmpty { registered = WordDictionary.textsByReading() }
        composing.insertAtCursorPosition(text, inputStyle: .direct)
        update()
    }

    func replaceLast(with text: String) {
        composing.deleteBackwardFromCursorPosition(count: 1)
        composing.insertAtCursorPosition(text, inputStyle: .direct)
        update()
    }

    /// 候補を選んでいるときは読みに戻し、そうでなければ 1 文字消す
    func deleteLast() {
        if selected != nil {
            selected = nil
            return
        }
        composing.deleteBackwardFromCursorPosition(count: 1)
        update()
    }

    func selectNext() {
        guard !candidates.isEmpty else { return }
        selected = selected.map { ($0 + 1) % candidates.count } ?? 0
    }

    /// 候補を確定して、確定した文字列を返す。読みが余れば入力中のまま残す
    func commit(_ candidate: KanaCandidate) -> String {
        if let converted = candidate.converted {
            converter?.setCompletedData(converted)
            composing = remainder(after: converted)
        } else {
            composing = ComposingText()
        }
        update()
        return candidate.text
    }

    /// 入力中の文字列をそのまま確定したことにして捨てる
    func clear() {
        composing = ComposingText()
        candidates = []
        selected = nil
        converter?.stopComposition()
    }

    /// メモリが足りないとき。次にかなを打ったら読み込み直す
    func releaseConverter() {
        if isEmpty { converter = nil }
    }

    private func remainder(after candidate: Candidate) -> ComposingText {
        var rest = composing
        rest.prefixComplete(composingCount: candidate.composingCount)
        return rest
    }

    private func update() {
        selected = nil
        guard !composing.isEmpty else { return clear() }
        let converter = self.converter ?? .withDefaultDictionary()
        self.converter = converter
        var seen = Set<String>()
        let own = (registered[reading] ?? []).map { KanaCandidate(text: $0, converted: nil) }
        let converted = converter.requestCandidates(composing, options: Self.options).mainResults
            .map { KanaCandidate(text: $0.text, converted: $0) }
        candidates = (own + converted).filter { seen.insert($0.text).inserted }
    }

    private static let options: ConvertRequestOptions = {
        // 学習しないので書き込まないが、指定は必須
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return ConvertRequestOptions(
            N_best: 10,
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
}

/// 小書き・濁点・半濁点の切り替え。押すたびに次の形へ回る
enum KanaModifier {
    private static let cycles = [
        "あぁ", "いぃ", "うぅゔ", "えぇ", "おぉ",
        "かが", "きぎ", "くぐ", "けげ", "こご",
        "さざ", "しじ", "すず", "せぜ", "そぞ",
        "ただ", "ちぢ", "つっづ", "てで", "とど",
        "はばぱ", "ひびぴ", "ふぶぷ", "へべぺ", "ほぼぽ",
        "やゃ", "ゆゅ", "よょ", "わゎ",
    ]

    static func next(of character: Character) -> String? {
        for cycle in cycles {
            if let index = cycle.firstIndex(of: character) {
                let next = cycle.index(after: index)
                return String(cycle[next == cycle.endIndex ? cycle.startIndex : next])
            }
        }
        return nil
    }
}
