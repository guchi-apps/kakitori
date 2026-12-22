import Foundation
import Observation

enum AppTab: Hashable {
    case home, history, settings
}

struct DayPoint: Identifiable {
    let date: Date
    let stat: DayStat
    var id: Date { date }
}

/// 本体アプリの 3 画面が共有する状態。設定は App Group に書き、キーボードが読む。
/// 履歴と集計はキーボードが書くので、アプリが前面に戻るたびに読み直す
@MainActor
@Observable
final class AppState {
    var tab = AppTab.home

    var talkMode = TalkMode.current {
        didSet { TalkMode.current = talkMode }
    }
    var polishEnabled = PolishSetting.isEnabled {
        didSet { PolishSetting.isEnabled = polishEnabled }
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

    private(set) var hasAPIKey = false
    private(set) var micGranted = false
    private(set) var speechGranted = false
    private(set) var keyboardSeen = false
    /// 新しい順
    private(set) var entries: [HistoryEntry] = []
    private(set) var stats: [String: DayStat] = [:]
    private(set) var words: [DictionaryWord] = []
    private(set) var dismissedWords: [String] = []
    /// 履歴と手で打った語から出す単語帳の候補
    private(set) var candidates: [String] = []
    /// 手で打った語の記録があるか（履歴が空でも消せるようにする）
    private(set) var hasTypedWords = false

    let speechModel = SpeechModel()

    func reload() async {
        refreshStatus()
        entries = InputHistory.load()
        stats = InputHistory.stats
        refreshDictionary()
        await speechModel.refresh()
    }

    func refreshStatus() {
        hasAPIKey = APIKeyStore.read() != nil
        micGranted = Permissions.micGranted
        speechGranted = Permissions.speechGranted
        keyboardSeen = KeyboardUsage.lastSeen != nil
    }

    func requestPermissions() {
        Permissions.request { [weak self] in self?.refreshStatus() }
    }

    // MARK: - 履歴

    func delete(_ entry: HistoryEntry) {
        InputHistory.delete(entry)
        entries.removeAll { $0.id == entry.id }
    }

    func deleteAllHistory() {
        InputHistory.deleteAll()
        TypedWords.deleteAll()
        entries = []
        refreshDictionary()
    }

    // MARK: - 単語帳

    func refreshDictionary() {
        words = WordDictionary.words
        dismissedWords = WordDictionary.dismissed
        let typed = TypedWords.counts
        hasTypedWords = !typed.isEmpty
        candidates = WordDictionary.candidates(from: entries.map(\.text), typed: typed, words: words,
                                               dismissed: dismissedWords)
    }

    /// 同じ ID があれば置き換え、無ければ足す
    func saveWord(_ word: DictionaryWord) {
        var all = WordDictionary.words
        if let index = all.firstIndex(where: { $0.id == word.id }) {
            all[index] = word
        } else if all.count < WordDictionary.limit {
            all.append(word)
        }
        WordDictionary.words = all
        refreshDictionary()
    }

    func deleteWord(_ word: DictionaryWord) {
        WordDictionary.words = WordDictionary.words.filter { $0.id != word.id }
        refreshDictionary()
    }

    func dismissCandidate(_ word: String) {
        WordDictionary.dismissed += [word]
        refreshDictionary()
    }

    func restoreCandidates() {
        WordDictionary.dismissed = []
        refreshDictionary()
    }

    // MARK: - 準備

    /// 使い始めるまでに残っている準備の数
    var pendingSetupCount: Int {
        var count = 0
        if !(micGranted && speechGranted) { count += 1 }
        if speechModel.state != .installed { count += 1 }
        if !keyboardSeen { count += 1 }
        if polishEnabled && !hasAPIKey { count += 1 }
        return count
    }

    // MARK: - 集計

    func stat(on date: Date) -> DayStat {
        stats[InputHistory.dayKey(for: date)] ?? DayStat()
    }

    /// 今日を最後にした 7 日分（古い順）
    var lastSevenDays: [DayPoint] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return (0..<7).reversed().compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: today).map { DayPoint(date: $0, stat: stat(on: $0)) }
        }
    }

    /// 今日入力した文（古い順）
    var todayEntries: [HistoryEntry] {
        entries.filter { Calendar.current.isDateInToday($0.date) }.reversed()
    }
}
