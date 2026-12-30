import Foundation
import KanaKanjiConverterModuleWithDefaultDictionary

/// 変換候補の 1 つ
struct KanaCandidate {
    let text: String
    /// 変換の結果。単語帳に登録した文字と打ち間違いを直した文（どちらも読み全体を置き換える）は nil
    let converted: Candidate?
    /// 打ち間違いを直した文
    var isCorrection = false
}

/// 入力中の読みと変換候補。入力欄への反映は `KeyboardViewController` が行う。
/// 変換は端末内だけで行い、学習はしない（打った文をどこにも残さない）。
/// 前の文に合わせる設定のときは、端末内のニューラル変換（zenz）も使う（#248）
@MainActor
final class KanaComposer {
    /// 打っている途中の文字列を変換後の表記で出し、前の文節から自動で確定する（ライブ変換。#204）
    var isLive = true
    /// 前の文に合わせるニューラル変換の重み。替えたら読み込んだ分を手放す
    var neuralModel = NeuralKanaModel.off {
        didSet {
            guard neuralModel != oldValue else { return }
            reportedFallback = false
            if zenzLoaded { unloadConverter() }
        }
    }
    /// 変換に渡すカーソルの前の文。確定した文字を足していく。nil は渡さない（パスワードの欄）
    private var context: String?
    private var zenzLoaded = false
    private var reportedFallback = false
    /// メモリの警告を受けたら、このプロセスでは辞書だけで変換する
    private static var memoryWarned = false
    /// 前の文のうち変換に使う長さ（ライブラリの既定と同じ）
    static let contextLength = 40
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
    /// 打ち間違いを探す変換器。`converter` と辞書は共有し、変換の途中結果は分ける
    private var dictionary: DicdataStore?
    private var typoConverter: KanaKanjiConverter?
    private var typoSearch: Task<Void, Never>?
    /// 打ち間違いを直した文を候補に足したとき
    var onCorrection: (() -> Void)?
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

    /// 打ち間違いを探す時間の割り振り。打鍵を待たせないように、手が止まってから少しずつ進める
    private enum TypoTiming {
        static let pause = Duration.milliseconds(500)
        /// 続けて変換する時間。これを超えたら打鍵を受け付ける
        static let slice = Duration.milliseconds(8)
    }

    /// 打ち始めに、カーソルの前の文を受け取る
    func setContext(_ text: String?) {
        context = text.map { String($0.suffix(Self.contextLength)) }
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
            appendContext(candidate.text)
            return candidate.text
        }
        return commit(converted)
    }

    func commit(_ candidate: Candidate) -> String {
        head = nil
        converter?.setCompletedData(candidate)
        composing = remainder(after: candidate)
        // 余った読みは、確定した文字を前の文に含めて変換し直す
        appendContext(candidate.text)
        update()
        return candidate.text
    }

    /// 入力中の文字列をそのまま確定したことにして捨てる
    func clear() {
        typoSearch?.cancel()
        composing = ComposingText()
        candidates = []
        selected = nil
        liveCandidate = nil
        head = nil
        converter?.stopComposition()
    }

    /// メモリが足りないとき。次にかなを打ったら読み込み直す
    func releaseConverter() {
        typoSearch?.cancel()
        typoConverter = nil
        if isEmpty { unloadConverter() }
    }

    /// iOS のメモリの警告。ニューラル変換を使っていたら、入力中でも手放して辞書だけに戻す
    func handleMemoryWarning() {
        guard zenzLoaded else { return releaseConverter() }
        Self.memoryWarned = true
        unloadConverter()
        SharedLog.add("zenz", "メモリの警告で辞書だけに戻す（\(MemoryUsage.summary)）")
    }

    private func unloadConverter() {
        typoSearch?.cancel()
        typoConverter = nil
        dictionary = nil
        converter = nil
        zenzLoaded = false
    }

    private func appendContext(_ text: String) {
        setContext(context.map { $0 + text })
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
        typoSearch?.cancel()
        selected = nil
        liveCandidate = nil
        guard !composing.isEmpty else { return clear() }
        let converter = self.converter ?? makeConverter()
        var seen = Set<String>()
        let own = (registered[reading] ?? []).map { KanaCandidate(text: $0, converted: nil) }
        let results = convert(with: converter)
        candidates = (own + results.map { KanaCandidate(text: $0.text, converted: $0) })
            .filter { seen.insert($0.text).inserted }
        // 1 文字のうちは漢字にしない。予測（読みより長い）や一部だけの候補は出さない
        let length = reading.count
        if isLive, length > 1 {
            liveCandidate = results.first { $0.rubyCount == length }
        }
        if let liveCandidate { offerReading(after: liveCandidate) }
        searchTypo()
    }

    private func makeConverter() -> KanaKanjiConverter {
        let dictionary = DicdataStore.withDefaultDictionary()
        self.dictionary = dictionary
        let converter = KanaKanjiConverter(dicdataStore: dictionary)
        self.converter = converter
        return converter
    }

    /// 手が止まったら打ち間違いを探し、直せるものがあれば候補に足す（#249）。下線の文字は置き換えない
    /// （しきい値を超えた直しにも別の文があるので、選んだときだけ入れる）
    private func searchTypo() {
        let reading = reading
        guard KanaTypo.lengths.contains(reading.count), let dictionary else { return }
        let converter = typoConverter ?? KanaKanjiConverter(dicdataStore: dictionary)
        typoConverter = converter
        // 打鍵・確定・消去のたびに取り消すので、結果が出たときの読みは探し始めと同じ
        typoSearch = Task { [weak self] in
            try? await Task.sleep(for: TypoTiming.pause)
            var search = KanaTypo.Search(reading: reading)
            var resumed = ContinuousClock.now
            while !Task.isCancelled, search.advance(with: converter) {
                if ContinuousClock.now - resumed < TypoTiming.slice { continue }
                try? await Task.sleep(for: .milliseconds(1))
                resumed = .now
            }
            guard !Task.isCancelled, let best = search.best else { return }
            self?.offerCorrection(best.text)
        }
    }

    /// 直した文を候補に足す。先頭の 2 つ（ライブ変換の表記と読み）の次に置き、「次候補」で選んでいる間は
    /// 選んでいる候補がずれないように、その次に置く
    private func offerCorrection(_ text: String) {
        let index = selected.map { $0 + 1 } ?? min(2, candidates.count)
        // ほかの候補の奥に同じ文があれば、前へ出す
        if let existing = candidates.firstIndex(where: { $0.text == text }) {
            guard existing > index else { return }
            candidates.remove(at: existing)
        }
        candidates.insert(KanaCandidate(text: text, converted: nil, isCorrection: true), at: index)
        onCorrection?()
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

    private func convert(with converter: KanaKanjiConverter) -> [Candidate] {
        guard let weight = availableWeight() else {
            return converter.requestCandidates(composing, options: Self.options(weight: nil, context: nil)).mainResults
        }
        let options = Self.options(weight: weight, context: context)
        if zenzLoaded { return converter.requestCandidates(composing, options: options).mainResults }
        // 読み込みの途中で iOS に止められると例外も出ないので、印を置いてから読み込む
        SharedLog.add("zenz", "\(neuralModel.rawValue) を読み込む（\(MemoryUsage.summary)）")
        NeuralKanaModel.crashed = neuralModel
        CFPreferencesAppSynchronize(AppGroup.id as CFString)
        let results = converter.requestCandidates(composing, options: options).mainResults
        NeuralKanaModel.crashed = nil
        zenzLoaded = true
        // 読み込めなかったときは、ライブラリが辞書だけで変換する
        let loaded = converter.zenzStatus == "load \(weight.absoluteString)"
        SharedLog.add("zenz", "\(loaded ? "読み込んで変換した" : "読み込みに失敗した")（\(MemoryUsage.summary)）")
        return results
    }

    /// ニューラル変換を使うときの重み。辞書だけで変換するときは nil
    private func availableWeight() -> URL? {
        // 1 文字のうちは漢字にしないので使わない（辞書を先に読み込み、空きはその後で見る）
        guard neuralModel != .off, !Self.memoryWarned, reading.count > 1 else { return nil }
        if !zenzLoaded, NeuralKanaModel.crashed == neuralModel {
            reportOnce("前回 \(neuralModel.rawValue) の読み込みの途中で止まったので辞書だけで変換")
            return nil
        }
        guard let weight = Bundle.main.url(forResource: "zenz-\(neuralModel.rawValue)", withExtension: "gguf")
        else { return nil }
        guard !zenzLoaded else { return weight }
        // 読み込む前に要る空き（MB）。M1 の Mac で測った増加からの仮の値
        let required = neuralModel == .small ? 50 : 40
        guard MemoryUsage.available >= required else {
            reportOnce("空きが \(required) MB 未満なので辞書だけで変換（\(MemoryUsage.summary)）")
            return nil
        }
        return weight
    }

    /// 打鍵のたびに同じ理由を残さない
    private func reportOnce(_ message: String) {
        guard !reportedFallback else { return }
        reportedFallback = true
        SharedLog.add("zenz", message)
    }

    private static func options(weight: URL?, context: String?) -> ConvertRequestOptions {
        // 学習しないので書き込まないが、指定は必須
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return ConvertRequestOptions(
            N_best: 10,
            // 指定しないと iOS だけオンになり、「ちかい」が「違い」になる（#358）。打ち間違いは `KanaTypo` で直す
            needTypoCorrection: false,
            requireJapanesePrediction: true,
            requireEnglishPrediction: false,
            keyboardLanguage: .ja_JP,
            learningType: .nothing,
            memoryDirectoryURL: directory,
            sharedContainerURL: directory,
            textReplacer: .empty,
            specialCandidateProviders: nil,
            zenzaiMode: weight.map {
                .on(weight: $0, inferenceLimit: 10, personalizationMode: nil,
                    versionDependentMode: .v3(.init(leftSideContext: context)))
            } ?? .off,
            metadata: .init(versionString: "kakitori")
        )
    }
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
