import Foundation

/// 音声入力で入れた文 1 件分
struct HistoryEntry: Codable, Identifiable, Hashable {
    let id: UUID
    let date: Date
    /// 入力した文（整形や単語帳で直したときは直した後）
    let text: String
    /// 整形や単語帳で文が変わったときの認識結果。変わっていなければ nil
    let raw: String?
}

/// 1 日分の集計。本文は持たないので、履歴を消しても残る
struct DayStat: Codable, Equatable {
    var count = 0
    var characters = 0
}

/// 入力した文の履歴と、日ごとの集計。キーボードが書き、本体アプリが読む・消す。
///
/// 話した内容は個人的なものなので、この端末の App Group の中だけに置く（保存した文を外部へは送らない。共有ログにも本文は書かない）。
/// ただし整形がオンのときは、何度も出る語が固有名詞の判定のために API へ送られ、固有名詞は `WordDictionary` が単語帳へ自動で登録する。
/// 1 件 1 ファイルにして、キーボードの追記と本体アプリの削除がぶつかっても他の件が消えないようにする。
/// ファイル名は「ミリ秒の時刻-ID.json」で、名前の順がそのまま新旧の順になる。
enum InputHistory {
    /// 残す件数の上限。超えたら古いものから消す
    static let limit = 500
    /// 集計を残す日数
    private static let statDays = 60

    private static let enabledKey = "historyEnabled"
    private static let statsKey = "dailyStats"

    /// 入力した文を残すか。本体アプリで切り替える。オフでも日ごとの集計（文字数と回数）は数える
    static var isEnabled: Bool {
        get { AppGroup.defaults?.object(forKey: enabledKey) as? Bool ?? true }
        set { AppGroup.defaults?.set(newValue, forKey: enabledKey) }
    }

    // MARK: - 書く（キーボード）

    /// 入力した文を記録し、履歴に残したときはその ID を返す。空の文（フィラーだけだった）は数えない
    @discardableResult
    static func record(text: String, raw: String, at date: Date = Date()) -> UUID? {
        guard !text.isEmpty else { return nil }
        addToStats(characters: text.count, at: date)
        guard isEnabled, let directory = directory(), BackupExclusion.apply(to: directory) else { return nil }
        let entry = HistoryEntry(id: UUID(), date: date, text: text, raw: raw == text ? nil : raw)
        let name = "\(Int64(date.timeIntervalSince1970 * 1000))-\(entry.id.uuidString).json"
        do {
            let data = try JSONEncoder().encode(entry)
            try data.write(to: directory.appendingPathComponent(name),
                           options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            SharedLog.add("history", "履歴を保存できませんでした: \(error.localizedDescription)")
            return nil
        }
        prune(in: directory)
        return entry.id
    }

    /// 「認識結果に戻す」や別のモードでの入れ直しで入力欄の文を置き換えたとき、記録も合わせる
    static func replace(_ id: UUID?, from old: String, to text: String, raw: String) {
        addToStats(characters: text.count - old.count, at: Date(), counted: false)
        guard let id, let directory = directory(),
              let name = fileNames(in: directory).first(where: { $0.contains(id.uuidString) }) else { return }
        let url = directory.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url),
              let entry = try? JSONDecoder().decode(HistoryEntry.self, from: data),
              let updated = try? JSONEncoder().encode(HistoryEntry(id: entry.id, date: entry.date, text: text,
                                                                   raw: raw == text ? nil : raw))
        else { return }
        try? updated.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: - 読む・消す（本体アプリ）

    /// 新しい順
    static func load() -> [HistoryEntry] {
        guard let directory = directory() else { return [] }
        let decoder = JSONDecoder()
        return fileNames(in: directory).reversed().compactMap { name in
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return nil }
            return try? decoder.decode(HistoryEntry.self, from: data)
        }
    }

    static func delete(_ entry: HistoryEntry) {
        guard let directory = directory() else { return }
        for name in fileNames(in: directory) where name.contains(entry.id.uuidString) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    static func deleteAll() {
        guard let directory = directory() else { return }
        for name in fileNames(in: directory) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    // MARK: - 集計

    /// 日付（yyyy-MM-dd）ごとの集計
    static var stats: [String: DayStat] {
        guard let data = AppGroup.defaults?.data(forKey: statsKey) else { return [:] }
        return (try? JSONDecoder().decode([String: DayStat].self, from: data)) ?? [:]
    }

    static func dayKey(for date: Date) -> String {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }

    private static func addToStats(characters: Int, at date: Date, counted: Bool = true) {
        var all = stats
        let key = dayKey(for: date)
        if counted { all[key, default: DayStat()].count += 1 }
        all[key, default: DayStat()].characters = max(0, all[key, default: DayStat()].characters + characters)
        // 古い日を落とす。キーは yyyy-MM-dd なので文字列の順が日付の順
        let kept = all.keys.sorted().suffix(statDays)
        all = all.filter { kept.contains($0.key) }
        if let data = try? JSONEncoder().encode(all) {
            AppGroup.defaults?.set(data, forKey: statsKey)
        }
    }

    // MARK: - ファイル

    /// フルアクセスの無いキーボードでは App Group に届かず nil になる
    private static func directory() -> URL? {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.id)
        else { return nil }
        let directory = container.appendingPathComponent("History", isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) {
            do {
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true,
                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            } catch {
                SharedLog.add("history", "履歴の置き場所を作れませんでした: \(error.localizedDescription)")
                return nil
            }
        }
        return directory
    }

    /// 古い順
    private static func fileNames(in directory: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }.sorted()
    }

    private static func prune(in directory: URL) {
        let names = fileNames(in: directory)
        guard names.count > limit else { return }
        for name in names.prefix(names.count - limit) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}
