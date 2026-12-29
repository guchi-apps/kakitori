import Foundation

/// 整形に使う AI のモデルと、100万トークンあたりの単価（ドル）
struct AIModel {
    /// API に渡すモデル名。使用量の記録のキーにもなる
    let id: String
    let name: String
    let provider: String
    /// 画面の集計を分ける提供元
    let source: AIProvider
    let inputPrice: Double
    let outputPrice: Double

    /// 定額のプランの枠を使い、トークンごとの請求が出ない。金額は従量課金だった場合の換算
    var isPlan: Bool { source == .chatGPT }

    /// Claude API で使うモデル。選んだ理由は eval/README.md
    static let polish = AIModel(id: "claude-sonnet-5-6", name: "Claude Sonnet 5.6", provider: "Anthropic",
                                source: .claude, inputPrice: 2, outputPrice: 10)

    /// ChatGPT のプランの枠で使うモデル（#245）。選んだ理由は eval/README.md。
    /// 単価は API の従量課金の公式の価格（2026-12-29 確認）。キャッシュの割引は数えない
    static let chatGPTPlan = AIModel(id: "gpt-6-luna", name: "GPT-6 Luna", provider: "OpenAI",
                                     source: .chatGPT, inputPrice: 0.1, outputPrice: 0.5)

    /// 記録に残りうるモデル。整形のモデルを替えても、前のモデルは記録が消える（60日）までここに残す
    static let all = [polish, chatGPTPlan]

    func cost(of tokens: AITokens) -> Double {
        inputCost(of: tokens) + outputCost(of: tokens)
    }

    func inputCost(of tokens: AITokens) -> Double {
        Double(tokens.input) * inputPrice / 1_000_000
    }

    func outputCost(of tokens: AITokens) -> Double {
        Double(tokens.output) * outputPrice / 1_000_000
    }
}

/// API を使った回数とトークン数
struct AITokens: Codable, Equatable {
    var count = 0
    var input = 0
    /// 思考の分も含む
    var output = 0

    var total: Int { input + output }

    static func + (left: AITokens, right: AITokens) -> AITokens {
        AITokens(count: left.count + right.count, input: left.input + right.input, output: left.output + right.output)
    }
}

/// 日ごと・モデルごとの API の使用量。キーボード（整形）と本体アプリ（単語の判定）が書き、本体アプリが読む。文の内容は持たない。
/// 金額は記録せず、表示するときに単価から計算する
enum AIUsage {
    /// 読んで足して全体を書き戻すので、本体アプリとキーボードが同じキーに書くと片方の加算が消える。
    /// 書き手ごとにキーを分け、読むときに合算する
    private static let keyboardKey = "aiUsage"
    private static let appKey = "aiUsageApp"
    private static let writingKey = Bundle.main.bundleURL.pathExtension == "appex" ? keyboardKey : appKey
    /// 同じプロセスの中で整形が重なったときの加算を守る
    private static let lock = NSLock()
    /// 記録を残す日数
    private static let keptDays = 60

    /// 日付（yyyy-MM-dd）→ モデル名 → 使用量
    static var records: [String: [String: AITokens]] {
        stored(keyboardKey).merging(stored(appKey)) { $0.merging($1, uniquingKeysWith: +) }
    }

    private static func stored(_ key: String) -> [String: [String: AITokens]] {
        guard let data = AppGroup.defaults?.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: [String: AITokens]].self, from: data)) ?? [:]
    }

    /// 1 回分を足す
    static func record(model: AIModel, input: Int, output: Int, at date: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        var all = stored(writingKey)
        let used = AITokens(count: 1, input: input, output: output)
        let day = InputHistory.dayKey(for: date)
        all[day, default: [:]][model.id] = (all[day]?[model.id] ?? AITokens()) + used
        // キーは yyyy-MM-dd なので文字列の順が日付の順
        let kept = Set(all.keys.sorted().suffix(keptDays))
        all = all.filter { kept.contains($0.key) }
        if let data = try? JSONEncoder().encode(all) {
            AppGroup.defaults?.set(data, forKey: writingKey)
        }
        AIUsageSender.schedule()
    }
}
