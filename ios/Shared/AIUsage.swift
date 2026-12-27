import Foundation

/// 整形に使う AI のモデルと、100万トークンあたりの単価（ドル）
struct AIModel {
    /// API に渡すモデル名。使用量の記録のキーにもなる
    let id: String
    let name: String
    let provider: String
    let inputPrice: Double
    let outputPrice: Double

    /// いま整形に使っているモデル。選んだ理由は eval/README.md
    static let polish = AIModel(id: "claude-sonnet-5-6", name: "Claude Sonnet 5.6", provider: "Anthropic",
                                inputPrice: 2, outputPrice: 10)

    /// 記録に残りうるモデル。整形のモデルを替えても、前のモデルは記録が消える（60日）までここに残す
    static let all = [polish]

    func cost(of tokens: AITokens) -> Double {
        (Double(tokens.input) * inputPrice + Double(tokens.output) * outputPrice) / 1_000_000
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
    private static let key = "aiUsage"
    /// 記録を残す日数
    private static let keptDays = 60

    /// 日付（yyyy-MM-dd）→ モデル名 → 使用量
    static var records: [String: [String: AITokens]] {
        guard let data = AppGroup.defaults?.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: [String: AITokens]].self, from: data)) ?? [:]
    }

    /// 1 回分を足す
    static func record(model: AIModel, input: Int, output: Int, at date: Date = Date()) {
        var all = records
        let used = AITokens(count: 1, input: input, output: output)
        let day = InputHistory.dayKey(for: date)
        all[day, default: [:]][model.id] = (all[day]?[model.id] ?? AITokens()) + used
        // キーは yyyy-MM-dd なので文字列の順が日付の順
        let kept = Set(all.keys.sorted().suffix(keptDays))
        all = all.filter { kept.contains($0.key) }
        if let data = try? JSONEncoder().encode(all) {
            AppGroup.defaults?.set(data, forKey: key)
        }
    }
}
