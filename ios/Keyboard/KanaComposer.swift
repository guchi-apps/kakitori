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
    /// 打っている途中の文字列を変換後の表記で出し、前の文節から自動で確定する（ライブ変換。#204）
    var isLive = true
    private var composing = ComposingText()
    private(set) var candidates: [KanaCandidate] = []
    /// 「次候補」で選んでいる候補
    private(set) var selected: Int?
    /// ライブ変換で、選ぶ前の下線部分に出している候補。読み全体にちょうど対応するもの
    private(set) var liveCandidate: Candidate?
    /// 直近の打鍵で先頭の文節がどうだったかと、それが続いた打鍵数
    private var head: (text: String, length: Int, count: Int)?
    /// 辞書を読み込むとメモリを使うので、かなを最初に打つまで作らない
    private var converter: KanaKanjiConverter?
    /// 単語帳に登録した読みと文字。打ち始めるたびに読み直す（本体アプリでの変更を反映する）
    private var registered: [String: [String]] = [:]

    /// 自動確定の条件。値は仮で、実機の体感で調整する
    private enum AutoCommit {
        /// 読みがこの文字数以上になるまでは確定しない
        static let readingLength = 16
        /// 先頭の文節の後ろに、この文字数以上の読みが残るときだけ確定する
        static let remainingLength = 8
        /// 先頭の文節が、この打鍵数だけ続けて同じなら確定する
        static let stableCount = 4
    }

    var isEmpty: Bool { composing.isEmpty }
    var reading: String { composing.convertTarget }

    /// 入力欄に下線付きで出す文字列
    var display: String {
        guard let selected, candidates.indices.contains(selected) else { return liveCandidate?.text ?? reading }
        let candidate = candidates[selected]
        guard let converted = candidate.converted else { return candidate.text }
        return candidate.text + remainder(after: converted).convertTarget
    }

    /// 読みを足す。ライブ変換で先頭の文節が落ち着いていれば確定して、その文字列を返す
    func append(_ text: String) -> String? {
        if composing.isEmpty { registered = WordDictionary.textsByReading() }
        insert(text)
        return commitStableHead()
    }

    func replaceLast(with text: String) {
        composing.deleteBackwardFromCursorPosition(count: 1)
        insert(text)
    }

    /// 候補を選んでいるときは選ぶ前の表示に戻し、そうでなければ 1 文字消す
    func deleteLast() {
        if selected != nil {
            selected = nil
            return
        }
        head = nil
        composing.deleteBackwardFromCursorPosition(count: 1)
        update()
    }

    func selectNext() {
        guard !candidates.isEmpty else { return }
        if let selected {
            self.selected = (selected + 1) % candidates.count
        } else {
            // ライブ変換で出ているのと同じ表記は、最初の「次候補」では飛ばす
            let shown = display
            selected = candidates.firstIndex { $0.text != shown } ?? 0
        }
    }

    /// 候補を確定して、確定した文字列を返す。読みが余れば入力中のまま残す
    func commit(_ candidate: KanaCandidate) -> String {
        guard let converted = candidate.converted else {
            head = nil
            composing = ComposingText()
            update()
            return candidate.text
        }
        return commit(converted)
    }

    func commit(_ candidate: Candidate) -> String {
        head = nil
        converter?.setCompletedData(candidate)
        composing = remainder(after: candidate)
        update()
        return candidate.text
    }

    /// 入力中の文字列をそのまま確定したことにして捨てる
    func clear() {
        composing = ComposingText()
        candidates = []
        selected = nil
        liveCandidate = nil
        head = nil
        converter?.stopComposition()
    }

    /// メモリが足りないとき。次にかなを打ったら読み込み直す
    func releaseConverter() {
        if isEmpty { converter = nil }
    }

    private func insert(_ text: String) {
        composing.insertAtCursorPosition(text, inputStyle: .direct)
        update()
    }

    private func commitStableHead() -> String? {
        guard let liveCandidate else {
            head = nil
            return nil
        }
        let first = Candidate.makePrefixClauseCandidate(data: liveCandidate.data)
        let length = first.rubyCount
        // 表示している表記の先頭と違う文節は確定しない（確定した途端に文字が変わらないように）
        guard length > 0, liveCandidate.text.hasPrefix(first.text) else {
            head = nil
            return nil
        }
        let previous = head.flatMap { $0.text == first.text && $0.length == length ? $0.count : nil } ?? 0
        head = (first.text, length, previous + 1)
        guard previous + 1 >= AutoCommit.stableCount,
              reading.count >= AutoCommit.readingLength,
              reading.count - length >= AutoCommit.remainingLength else { return nil }
        return commit(first)
    }

    private func remainder(after candidate: Candidate) -> ComposingText {
        var rest = composing
        rest.prefixComplete(composingCount: candidate.composingCount)
        return rest
    }

    private func update() {
        selected = nil
        liveCandidate = nil
        guard !composing.isEmpty else { return clear() }
        let converter = self.converter ?? .withDefaultDictionary()
        self.converter = converter
        var seen = Set<String>()
        let own = (registered[reading] ?? []).map { KanaCandidate(text: $0, converted: nil) }
        let results = converter.requestCandidates(composing, options: Self.options).mainResults
        candidates = (own + results.map { KanaCandidate(text: $0.text, converted: $0) })
            .filter { seen.insert($0.text).inserted }
        // 1 文字のうちは漢字にしない。予測（読みより長い）や一部だけの候補は出さない
        let length = reading.count
        if isLive, length > 1 {
            liveCandidate = results.first { $0.rubyCount == length }
        }
        if let liveCandidate { offerReading(after: liveCandidate) }
    }

    /// ライブ変換では下線が読みのままにならないので、かなで確定できるように読みを 2 番目の候補にする
    /// （「次候補」1 回か、候補のタップで選ぶ）。単語帳に登録した文字があれば、その後ろに並べる
    private func offerReading(after live: Candidate) {
        guard live.text != reading else { return }
        let kana = candidates.first { $0.text == reading }
            ?? KanaCandidate(text: reading, converted: Candidate(
                text: reading, value: live.value, composingCount: .surfaceCount(reading.count),
                lastMid: live.lastMid, data: []))
        let own = candidates.prefix { $0.converted == nil }
        let ownCount = own.count
        let ownTexts = Set(own.map(\.text))
        candidates.removeAll { $0.converted != nil && ($0.text == reading || $0.text == live.text) }
        let added = [KanaCandidate(text: live.text, converted: live), kana].filter { !ownTexts.contains($0.text) }
        candidates.insert(contentsOf: added, at: ownCount)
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
