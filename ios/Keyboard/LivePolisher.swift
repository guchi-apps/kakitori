import Foundation

/// 録音中の文を、話の切れ目ごとに整えておく（#195）。整えた文は帯に出すだけで、入力欄には入れない。
/// 後からの言い直しや段落分けも反映できるように、毎回ここまでの全文を整え直す。
/// 止めたときの文がすでに整えてあれば、その結果をそのまま入力に使う
@MainActor
final class LivePolisher {
    /// 送るタイミング。値は仮で、調整はここだけで行う
    private enum Timing {
        /// これだけの間、聞き取った文が変わらなければ話の切れ目とみなす（秒）
        static let pause: TimeInterval = 0.8
        /// 切れ目が無くても、まだ整えていない文がこの文字数たまったら送る
        static let backlog = 60
        /// これより短い文は送らない
        static let minimum = 5
        /// 続けてこの回数失敗したら、この録音ではもう送らない
        static let failureLimit = 2
    }

    /// 帯の表示が変わった
    var onChange: (() -> Void)?
    /// いま送ってよいか。切れ目を待つ間に画面の外へ移ることがあるので、送る直前に確かめる
    var canSend: () -> Bool = { true }
    /// この録音で整えた回数
    private(set) var count = 0
    /// 失敗が続いていない。false の間は、整えない録音と同じ表示にする
    var isWorking: Bool { failures < Timing.failureLimit }

    private var mode = PolishMode.talk
    private var heard = ""
    private var lastSent = ""
    private var latest: (source: String, text: String)?
    private var request: (source: String, task: Task<String, Error>)?
    /// `reset` の後に、前の通信の結果を受け取らないための番号。
    /// 途中で切っても課金されるので、通信は取り消さず、使用量（`AIUsage`）だけ記録させる
    private var generation = 0
    private var failures = 0
    private var isPaused = false
    private var isHeld = true
    private var pauseTimer: Timer?

    /// 録音中の、ここまでの認識結果を渡す。同じ文で何度呼んでもよい
    func update(heard new: String, mode newMode: PolishMode) {
        if newMode != mode {
            reset()
            mode = newMode
        }
        guard isHeld || new != heard else { return }
        isHeld = false
        heard = new
        isPaused = false
        pauseTimer?.invalidate()
        pauseTimer = Timer.scheduledTimer(withTimeInterval: Timing.pause, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isPaused = true
                self?.sendIfNeeded()
            }
        }
        sendIfNeeded()
    }

    /// 新しく送るのをやめる。整えた文と、返事を待っている通信は残す
    func hold() {
        isHeld = true
        pauseTimer?.invalidate()
        pauseTimer = nil
    }

    func reset() {
        hold()
        generation += 1
        request = nil
        latest = nil
        heard = ""
        lastSent = ""
        failures = 0
        count = 0
    }

    /// 帯に出す文。`polished` は整えた文、`rest` はその後に聞き取ったまだ整えていない文。
    /// まだ整えた文が無ければ nil
    func display(for raw: String) -> (polished: String, rest: String)? {
        guard let latest else { return nil }
        // 認識は確定するまで前のほうも書き換わることがある。そのたびに整えた文が灰色へ戻らないように残し、
        // 続きは長さで切り分ける。区切りの少しのずれは、次に整えた文で直る
        var rest = raw.dropFirst(latest.source.count)
        // 確定したときに足される句点が、整えた文の句点と重ならないようにする
        if latest.text.last?.isPunctuation == true { rest = rest.drop { "、。".contains($0) } }
        guard !latest.text.isEmpty || !rest.isEmpty else { return nil }
        return (latest.text, String(rest))
    }

    /// 確定した認識結果を整えた文。同じ文の返事を待っているところなら、それを待つ。まだ送っていなければ nil
    func result(for raw: String, mode wanted: PolishMode) async throws -> String? {
        guard wanted == mode else { return nil }
        if let latest, Self.isSame(latest.source, raw) { return latest.text }
        if let request, Self.isSame(request.source, raw) { return try await request.task.value }
        return nil
    }

    private func sendIfNeeded() {
        guard !isHeld, canSend(), isWorking, request == nil, heard.count >= Timing.minimum, !Self.isSame(heard, lastSent),
              isPaused || heard.count - lastSent.count >= Timing.backlog,
              let apiKey = APIKeyStore.read() else { return }
        let source = heard
        let text = WordDictionary.apply(source, words: WordDictionary.words)
        let words = WordDictionary.allWords
        let mode = mode
        let generation = generation
        lastSent = source
        count += 1
        let task = Task { try await TextPolisher.polish(text, mode: mode, words: words, apiKey: apiKey) }
        request = (source, task)
        Task { [weak self] in
            let result = await task.result
            guard let self, self.generation == generation else { return }
            self.request = nil
            switch result {
            case .success(let polished):
                self.failures = 0
                self.latest = (source, polished)
            case .failure(let error):
                self.failures += 1
                let reason = (error as? TextPolisher.Failure).map { "\($0)" } ?? "unknown"
                SharedLog.add("polish", "録音中の整形失敗（\(mode.rawValue)）: \(reason)")
            }
            self.onChange?()
            self.sendIfNeeded()
        }
    }

    /// 句読点は整形で付け直すので、句読点と空白だけの違いは同じ文とみなす
    private static func isSame(_ left: String, _ right: String) -> Bool {
        func letters(_ text: String) -> String { text.filter { !"、。".contains($0) && !$0.isWhitespace } }
        return letters(left) == letters(right)
    }
}
