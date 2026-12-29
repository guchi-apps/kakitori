import Foundation
import Observation

enum AppTab: Hashable {
    case home, history, ai, settings
}

struct DayPoint: Identifiable {
    let date: Date
    let stat: DayStat
    var id: Date { date }
}

/// 1つの提供元の使用量と利用料の目安（ドル）。ChatGPT の金額は従量課金だった場合の換算
struct AIUsageSummary {
    var used = AITokens()
    var inputCost = 0.0
    var outputCost = 0.0
    var cost: Double { inputCost + outputCost }

    /// モデルごとの使用量に単価を掛けて、`source` の分を足す
    init(_ models: [String: AITokens], of source: AIProvider) {
        for model in AIModel.all where model.source == source {
            guard let tokens = models[model.id] else { continue }
            used = used + tokens
            inputCost += model.inputCost(of: tokens)
            outputCost += model.outputCost(of: tokens)
        }
    }
}

struct AIDayPoint: Identifiable {
    let date: Date
    let claude: AIUsageSummary
    let chatGPT: AIUsageSummary
    var tokens: Int { claude.used.total + chatGPT.used.total }
    var id: Date { date }
}

/// 本体アプリの 4 画面が共有する状態。設定は App Group に書き、キーボードが読む。
/// 履歴・集計・AI の使用量はキーボードが書くので、アプリが前面に戻るたびに読み直す
@MainActor
@Observable
final class AppState {
    var tab = AppTab.home

    var talkMode = TalkMode.current {
        didSet { TalkMode.current = talkMode }
    }
    var liveConversionEnabled = LiveConversionSetting.isEnabled {
        didSet { LiveConversionSetting.isEnabled = liveConversionEnabled }
    }
    var neuralKanaModel = NeuralKanaModel.current {
        didSet {
            NeuralKanaModel.current = neuralKanaModel
            stoppedNeuralKanaModel = NeuralKanaModel.crashed
        }
    }
    /// 読み込みの途中で止まり、キーボードが使うのをやめた重み。選び直すと消える
    private(set) var stoppedNeuralKanaModel = NeuralKanaModel.crashed
    var polishEnabled = PolishSetting.isEnabled {
        didSet { PolishSetting.isEnabled = polishEnabled }
    }
    var aiProvider = AIProvider.current {
        didSet {
            AIProvider.current = aiProvider
            refreshStatus()
        }
    }
    var livePolishEnabled = LivePolishSetting.isEnabled {
        didSet { LivePolishSetting.isEnabled = livePolishEnabled }
    }
    var historyEnabled = InputHistory.isEnabled {
        didSet {
            InputHistory.isEnabled = historyEnabled
            // 残さない設定にしたら、手で打った語の記録も持たない
            if !historyEnabled {
                TypedWords.deleteAll()
                refreshDictionary()
            }
        }
    }

    /// 「入力した文を残す」の案内を見たか。初期値がオンなので、気づかないまま溜まらないよう一度だけ出す
    var historyNoticeSeen = UserDefaults.standard.bool(forKey: "historyNoticeSeen") {
        didSet { UserDefaults.standard.set(historyNoticeSeen, forKey: "historyNoticeSeen") }
    }

    /// 単語を外部へ送る案内を確認したか。上の案内を閉じ済みの人にも一度だけ知らせる。
    /// 確認するまで固有名詞の判定は送らない。前の版の案内（`autoWordsNoticeSeen`）は判定に触れていないので引き継がない
    var wordSendNoticeSeen = UserDefaults.standard.bool(forKey: "wordSendNoticeSeen") {
        didSet {
            UserDefaults.standard.set(wordSendNoticeSeen, forKey: "wordSendNoticeSeen")
            if wordSendNoticeSeen { refreshDictionary() }
        }
    }

    /// 判定を待っている語があるか
    private(set) var hasUnjudgedWords = false

    /// 単語を送る案内をホームに出すか
    var needsWordSendNotice: Bool {
        !wordSendNoticeSeen && (!autoWords.isEmpty || (polishEnabled && isAIReady && hasUnjudgedWords))
    }

    private(set) var hasAPIKey = false
    private(set) var isChatGPTLoggedIn = false
    /// ログインした記録がある（ログインが切れた後も残る）
    private(set) var isChatGPTRegistered = false
    /// 選んだ AI を使う準備ができている
    private(set) var isAIReady = false
    private(set) var micGranted = false
    private(set) var speechGranted = false
    private(set) var keyboardSeen = false
    /// 新しい順
    private(set) var entries: [HistoryEntry] = []
    private(set) var stats: [String: DayStat] = [:]
    /// 日付 → モデル名 → AI の使用量
    private(set) var aiUsage: [String: [String: AITokens]] = [:]
    /// ステータスハブへ使用量を送るトークンがある（#210）
    private(set) var hasUsageToken = false
    private(set) var usageSendStatus = AIUsageSender.Status()
    /// 単語帳に自分で登録・編集した語
    private(set) var words: [DictionaryWord] = []
    /// キーボードだけで使う登録
    private(set) var keyboardEntries: [KeyboardEntry] = []
    /// 履歴から自動で登録した語
    private(set) var autoWords: [String] = []
    private(set) var dismissedWords: [String] = []
    /// 手で打った語から出す単語帳の候補
    private(set) var candidates: [String] = []
    /// 手で打った語の記録があるか（履歴が空でも消せるようにする）
    private(set) var hasTypedWords = false

    let speechModel = SpeechModel()

    func reload() async {
        refreshStatus()
        entries = InputHistory.load()
        stats = InputHistory.stats
        refreshAIUsage()
        refreshDictionary()
        await speechModel.refresh()
        // 認識モデルの確認を通信で待たせないよう、最後に送る
        await sendUsage()
    }

    func refreshStatus() {
        hasAPIKey = APIKeyStore.read() != nil
        isChatGPTLoggedIn = ChatGPTAccount.isLoggedIn
        isChatGPTRegistered = ChatGPTAccount.isRegistered
        isAIReady = aiProvider == .claude ? hasAPIKey : isChatGPTLoggedIn
        micGranted = Permissions.micGranted
        speechGranted = Permissions.speechGranted
        keyboardSeen = KeyboardUsage.lastSeen != nil
        stoppedNeuralKanaModel = NeuralKanaModel.crashed
    }

    func requestPermissions() {
        Permissions.request { [weak self] in self?.refreshStatus() }
    }

    // MARK: - 履歴

    func delete(_ entry: HistoryEntry) {
        InputHistory.delete(entry.id)
        entries.removeAll { $0.id == entry.id }
        refreshDictionary()
    }

    func deleteAllHistory() {
        InputHistory.deleteAll()
        TypedWords.deleteAll()
        WordDictionary.deleteVerdicts()
        entries = []
        refreshDictionary()
    }

    // MARK: - 単語帳

    func refreshDictionary() {
        words = WordDictionary.words
        keyboardEntries = WordDictionary.keyboardEntries
        dismissedWords = WordDictionary.dismissed
        let texts = InputHistory.enteredTexts(in: entries)
        WordDictionary.refreshAutoWords(from: texts)
        autoWords = WordDictionary.autoWords
        let typed = TypedWords.counts
        hasTypedWords = !typed.isEmpty
        candidates = WordDictionary.candidates(from: texts, typed: typed, words: words,
                                               autoWords: autoWords, dismissed: dismissedWords)
        hasUnjudgedWords = !WordDictionary.unjudgedWords(in: texts).isEmpty
        judgeWords()
    }

    private var isJudgingWords = false

    /// 履歴に何度も出る語のうち未判定のものを、固有名詞かどうか API で判定して単語帳を作り直す。
    /// 案内を確認する前と整形がオフの間は何も送らない。失敗したら次に単語帳を読み直すときにやり直す
    private func judgeWords() {
        guard !isJudgingWords, wordSendNoticeSeen, polishEnabled, let access = AIAccess.current else { return }
        let unjudged = WordDictionary.unjudgedWords(in: InputHistory.enteredTexts(in: entries))
        guard !unjudged.isEmpty else { return }
        isJudgingWords = true
        Task {
            let proper = try? await TextPolisher.properNouns(in: unjudged, access: access)
            isJudgingWords = false
            refreshAIUsage()
            // 判定の途中で ChatGPT のログインが切れたことが分かる
            refreshStatus()
            guard let proper else { return }
            // 待つ間に履歴を消していたら、その語の判定は残らない
            WordDictionary.recordVerdicts(unjudged, proper: proper, history: InputHistory.enteredTexts(in: entries))
            refreshDictionary()
        }
    }

    /// 同じ ID があれば置き換え、無ければ足す。
    /// 表記を直したとき（`original` と違うとき）は、元の表記が自動でまた登録されないようにする
    func saveWord(_ word: DictionaryWord, replacing original: String = "") {
        var all = WordDictionary.words
        if let index = all.firstIndex(where: { $0.id == word.id }) {
            all[index] = word
        } else if all.count < WordDictionary.limit {
            all.append(word)
        } else {
            return
        }
        WordDictionary.words = all
        if !original.isEmpty, original.lowercased() != word.word.lowercased() { dismiss(original) }
        // 登録し直した語は「消した単語」から外す
        restoreWord(word.word)
    }

    func deleteWord(_ word: DictionaryWord) {
        WordDictionary.words = WordDictionary.words.filter { $0.id != word.id }
        dismissWord(word.word)
    }

    /// 同じ ID があれば置き換え、無ければ足す
    func saveKeyboardEntry(_ entry: KeyboardEntry) {
        var all = WordDictionary.keyboardEntries
        if let index = all.firstIndex(where: { $0.id == entry.id }) {
            all[index] = entry
        } else if all.count < WordDictionary.keyboardEntryLimit {
            all.append(entry)
        } else {
            return
        }
        WordDictionary.keyboardEntries = all
        refreshDictionary()
    }

    func deleteKeyboardEntry(_ entry: KeyboardEntry) {
        WordDictionary.keyboardEntries = WordDictionary.keyboardEntries.filter { $0.id != entry.id }
        refreshDictionary()
    }

    /// 自動で登録した語を消す。候補を「出さない」にするのも同じ
    func dismissWord(_ word: String) {
        dismiss(word)
        refreshDictionary()
    }

    func restoreWord(_ word: String) {
        WordDictionary.dismissed.removeAll { $0.lowercased() == word.lowercased() }
        refreshDictionary()
    }

    private func dismiss(_ word: String) {
        WordDictionary.dismissed = WordDictionary.dismissed.filter { $0.lowercased() != word.lowercased() } + [word]
    }

    // MARK: - 準備

    /// 使い始めるまでに残っている準備の数
    var pendingSetupCount: Int {
        var count = 0
        if !(micGranted && speechGranted) { count += 1 }
        if speechModel.state != .installed { count += 1 }
        if !keyboardSeen { count += 1 }
        if polishEnabled && !isAIReady { count += 1 }
        return count
    }

    // MARK: - 集計

    func stat(on date: Date) -> DayStat {
        stats[InputHistory.dayKey(for: date)] ?? DayStat()
    }

    /// 今日を最後にした 7 日分（古い順）
    var lastSevenDays: [DayPoint] {
        lastSevenDates.map { DayPoint(date: $0, stat: stat(on: $0)) }
    }

    private var lastSevenDates: [Date] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return (0..<7).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
    }

    /// 今日入力した文（古い順）
    var todayEntries: [HistoryEntry] {
        entries.filter { $0.isHeld != true && Calendar.current.isDateInToday($0.date) }.reversed()
    }

    // MARK: - AI の使用量

    func refreshAIUsage() {
        aiUsage = AIUsage.records
        refreshUsageStatus()
    }

    func refreshUsageStatus() {
        hasUsageToken = AIUsageSender.hasToken
        usageSendStatus = AIUsageSender.status
    }

    func sendUsage(force: Bool = false) async {
        await AIUsageSender.send(force: force)
        refreshUsageStatus()
    }

    func aiSummaryThisMonth(_ source: AIProvider) -> AIUsageSummary {
        AIUsageSummary(aiThisMonth, of: source)
    }

    /// 今日を最後にした 7 日分（古い順）
    var aiLastSevenDays: [AIDayPoint] {
        lastSevenDates.map { date in
            let models = aiUsage[InputHistory.dayKey(for: date)] ?? [:]
            return AIDayPoint(date: date, claude: AIUsageSummary(models, of: .claude),
                              chatGPT: AIUsageSummary(models, of: .chatGPT))
        }
    }

    /// 今月のモデルごとの使用量
    private var aiThisMonth: [String: AITokens] {
        // 日付のキー（yyyy-MM-dd）の年月の部分
        let month = InputHistory.dayKey(for: Date()).prefix(7)
        return aiUsage.filter { $0.key.hasPrefix(month) }.values
            .reduce(into: [:]) { $0.merge($1, uniquingKeysWith: +) }
    }
}
