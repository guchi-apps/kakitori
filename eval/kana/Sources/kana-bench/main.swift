import Foundation
import FoundationModels
import KanaKanjiConverterModuleWithDefaultDictionary

// かなの変換の比較（#219）のうち、端末内で動く手段を測る。結果は 1 件 1 行の JSON で標準出力へ出す。
//   kana-bench <例文.jsonl> dict                 端末内の辞書（アプリと同じ）
//   kana-bench <例文.jsonl> dict-correct         打ち間違いの例文を正しい読みで変換したとき（上限の目安）
//   kana-bench <例文.jsonl> zenz <重み.gguf>     ニューラル変換
//   kana-bench <例文.jsonl> fix                  アプリと同じ打ち間違いの直し（#249）
//   kana-bench <例文.jsonl> typo                 読みを 1 か所変えた候補を混ぜた、選ばせるための候補
//   kana-bench <例文.jsonl> apple <指示文.txt>   Apple の端末内モデルに変換させる
//   kana-bench <例文.jsonl> apple-choose <候補.jsonl>  Apple の端末内モデルに typo の候補から選ばせる

struct Case: Decodable { let id, context, input, reading: String }

struct Row: Codable {
    var id: String
    var output: String
    var candidates: [String] = []
    /// typo だけ。candidates と同じ順の、辞書の点数（大きいほど自然）と、読みを変えたものか
    var values: [Double]?
    var edited: [Bool]?
    /// 1 件分の時間。1 文字ずつ打つ手段では、最後の 1 打鍵と、いちばん遅い 1 打鍵
    var seconds: Double
    var slowest: Double?
    /// 起動直後から増えたメモリ（MB）
    var memory: Double
    var error: String?
}

func footprint() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    _ = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return Double(info.phys_footprint) / 1_048_576
}

func readLines<T: Decodable>(_ path: String, as type: T.Type) throws -> [T] {
    try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n")
        .map { try JSONDecoder().decode(T.self, from: Data($0.utf8)) }
}

func measure<T>(_ body: () throws -> T) rethrows -> (T, Double) {
    let start = ContinuousClock.now
    let value = try body()
    return (value, (ContinuousClock.now - start) / .seconds(1))
}

func options(zenz: URL? = nil, context: String = "") -> ConvertRequestOptions {
    let directory = FileManager.default.temporaryDirectory
    return ConvertRequestOptions(
        // 既定が OS で違う（iOS だけオン）ので、アプリと同じ値を書く（#358）
        N_best: 10, needTypoCorrection: false, requireJapanesePrediction: true, requireEnglishPrediction: false,
        keyboardLanguage: .ja_JP,
        learningType: .nothing, memoryDirectoryURL: directory, sharedContainerURL: directory,
        textReplacer: .empty, specialCandidateProviders: nil,
        zenzaiMode: zenz.map {
            .on(weight: $0, inferenceLimit: 10, personalizationMode: nil,
                versionDependentMode: .v3(.init(leftSideContext: context)))
        } ?? .off,
        metadata: .init(versionString: "kakitori"))
}

/// 読み全体に対応する候補だけ（アプリのライブ変換と同じ選び方）
func whole(_ results: [Candidate], length: Int) -> [Candidate] {
    var seen = Set<String>()
    return results.filter { $0.rubyCount == length && seen.insert($0.text).inserted }
}

/// 読みを 1 か所だけ変えたもの。フリックの向き・濁点・小書きの間違い、重複、入れ替わり、よく抜ける文字
func edits(of reading: String) -> [String] {
    let rows = ["あいうえおぁぃぅぇぉ", "かきくけこがぎぐげご", "さしすせそざじずぜぞ", "たちつてとっだぢづでど",
                "なにぬねの", "はひふへほばびぶべぼぱぴぷぺぽ", "まみむめも", "やゆよゃゅょ", "らりるれろ", "わをんー"]
    let missing = "いうんっくしてたでえ"
    let text = Array(reading)
    var results: [[Character]] = []
    for i in text.indices {
        for other in rows.first(where: { $0.contains(text[i]) }) ?? "" where other != text[i] {
            var copy = text; copy[i] = other; results.append(copy)
        }
        var shorter = text; shorter.remove(at: i); results.append(shorter)
        if i + 1 < text.count { var copy = text; copy.swapAt(i, i + 1); results.append(copy) }
        for other in missing { var copy = text; copy.insert(other, at: i + 1); results.append(copy) }
    }
    return Array(Set(results.map { String($0) }).subtracting([reading])).sorted()
}

let arguments = CommandLine.arguments
let cases = try readLines(arguments[1], as: Case.self)
let mode = arguments[2]
let base = footprint()
let encoder = JSONEncoder()
encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]

func emit(_ row: Row) throws {
    print(String(decoding: try encoder.encode(row), as: UTF8.self))
    fflush(stdout)
}

@MainActor
func convertAll(zenz: URL?, correct: Bool) throws {
    let converter = KanaKanjiConverter.withDefaultDictionary()
    // 1 件目に読み込みの時間が乗らないように
    var warm = ComposingText(); warm.insertAtCursorPosition("てすと", inputStyle: .direct)
    _ = converter.requestCandidates(warm, options: options(zenz: zenz))
    for item in cases {
        converter.stopComposition()
        let settings = options(zenz: zenz, context: item.context)
        let reading = correct ? item.reading : item.input
        var composing = ComposingText()
        var results: [Candidate] = [], last = 0.0, slowest = 0.0
        for character in reading {
            composing.insertAtCursorPosition(String(character), inputStyle: .direct)
            (results, last) = measure { converter.requestCandidates(composing, options: settings).mainResults }
            slowest = max(slowest, last)
        }
        let texts = whole(results, length: reading.count).map(\.text)
        try emit(Row(id: item.id, output: texts.first ?? reading, candidates: Array(texts.prefix(10)),
                     seconds: last, slowest: slowest, memory: footprint() - base))
    }
}

@MainActor
func typoAll() throws {
    let converter = KanaKanjiConverter.withDefaultDictionary()
    func convert(_ reading: String) -> [Candidate] {
        converter.stopComposition()
        var composing = ComposingText()
        composing.insertAtCursorPosition(reading, inputStyle: .direct)
        return whole(converter.requestCandidates(composing, options: options()).mainResults, length: reading.count)
    }
    _ = convert("てすと")
    for item in cases {
        let (picked, seconds) = measure { () -> [(Candidate, Bool)] in
            let own = convert(item.input)
            let changed = edits(of: item.input).compactMap { reading in autoreleasepool { convert(reading).first } }
                .sorted { $0.value > $1.value }
            var seen = Set<String>()
            return (own.prefix(8).map { ($0, false) } + changed.prefix(24).map { ($0, true) })
                .filter { seen.insert($0.0.text).inserted }
        }
        let texts = picked.map(\.0.text)
        try emit(Row(id: item.id, output: texts.first ?? item.input, candidates: texts,
                     values: picked.map { Double($0.0.value) }, edited: picked.map(\.1),
                     seconds: seconds, memory: footprint() - base))
    }
}

func message(_ item: Case) -> String {
    "<context>\(item.context)</context>\n<reading>\(item.input)</reading>"
}

func ask(_ item: Case, instructions: String, prompt: String, limit: Int, read: (String) -> String) async throws {
    let session = LanguageModelSession(instructions: instructions)
    let start = ContinuousClock.now
    var output = "", failure: String?
    do {
        output = read(try await session.respond(
            to: prompt, options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: limit)
        ).content.trimmingCharacters(in: .whitespacesAndNewlines))
    } catch {
        failure = "\(error)".prefix(200).description
    }
    try emit(Row(id: item.id, output: output, seconds: (ContinuousClock.now - start) / .seconds(1),
                 memory: footprint() - base, error: failure))
}

/// アプリと同じ打ち間違いの直し（`KanaTypo`）。直した文が無ければ、読みどおりの候補を出力にする
@MainActor
func fixAll() throws {
    let dictionary = DicdataStore.withDefaultDictionary()
    let converter = KanaKanjiConverter(dicdataStore: dictionary)
    let typoConverter = KanaKanjiConverter(dicdataStore: dictionary)
    func convert(_ reading: String) -> Candidate? {
        converter.stopComposition()
        var composing = ComposingText()
        composing.insertAtCursorPosition(reading, inputStyle: .direct)
        return whole(converter.requestCandidates(composing, options: KanaTypo.options).mainResults,
                     length: reading.count).first
    }
    _ = convert("てすと")
    for item in cases {
        let own = convert(item.input)?.text ?? item.input
        let (best, seconds) = measure { () -> Candidate? in
            guard KanaTypo.lengths.contains(item.input.count) else { return nil }
            var search = KanaTypo.Search(reading: item.input)
            while autoreleasepool(invoking: { search.advance(with: typoConverter) }) {}
            return search.best
        }
        try emit(Row(id: item.id, output: best?.text ?? own, edited: [best != nil && best?.text != own],
                     seconds: seconds, memory: footprint() - base))
    }
}

switch mode {
case "fix": try fixAll()
case "dict": try convertAll(zenz: nil, correct: false)
case "dict-correct": try convertAll(zenz: nil, correct: true)
case "zenz": try convertAll(zenz: URL(fileURLWithPath: arguments[3]), correct: false)
case "typo": try typoAll()
case "apple":
    let instructions = try String(contentsOfFile: arguments[3], encoding: .utf8)
    for item in cases { try await ask(item, instructions: instructions, prompt: message(item), limit: 120) { $0 } }
case "apple-choose":
    let lists = Dictionary(uniqueKeysWithValues: try readLines(arguments[3], as: Row.self).map { ($0.id, $0.candidates) })
    for item in cases {
        let texts = lists[item.id] ?? []
        let list = texts.enumerated().map { "\($0 + 1). \($1)" }.joined(separator: "\n")
        try await ask(item, instructions: """
            日本語入力の変換候補から、前の文に続けて打とうとした文として最も自然なものを1つ選び、番号の数字だけを答えます。\
            読みには打ち間違いが1か所あることがあります。無ければ読みどおりの候補を選びます。
            """, prompt: "\(message(item))\n<candidates>\n\(list)\n</candidates>", limit: 8) { answer in
            let digits = answer.drop { !$0.isNumber }.prefix { $0.isNumber }
            guard let number = Int(digits), texts.indices.contains(number - 1) else { return answer }
            return texts[number - 1]
        }
    }
default: fatalError("知らない手段: \(mode)")
}
