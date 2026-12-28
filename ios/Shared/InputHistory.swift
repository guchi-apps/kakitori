import Foundation

/// 音声入力で入れた文 1 件分
struct HistoryEntry: Codable, Identifiable, Hashable {
    let id: UUID
    let date: Date
    /// 入力した文（整形や単語帳で直したときは直した後）
    let text: String
    /// 整形や単語帳で文が変わったときの認識結果。変わっていなければ nil
    let raw: String?
    /// 聞き取ったが、まだ入力欄に入れていない（#231）。入れたら nil に戻る
    var isHeld: Bool?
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

    /// 入力した文を記録し、履歴に残したときはその ID を返す。空の文（フィラーだけだった）は数えない。
    /// `held` は、入力する前に `hold` で残した記録の ID。二重に残さず、入力した記録に置き換える。
    /// 残した後で履歴をオフにしていたら、「未入力」のまま残らないように消す
    @discardableResult
    static func record(text: String, raw: String, held: UUID? = nil, at date: Date = Date()) -> UUID? {
        guard !text.isEmpty else {
            if let held { delete(held) }
            return nil
        }
        addToStats(characters: text.count, at: date)
        guard isEnabled else {
            if let held { delete(held) }
            return nil
        }
        guard let directory = directory() else { return nil }
        let old = held.flatMap { fileName(of: $0, in: directory) }
        let entry = HistoryEntry(id: held ?? UUID(), date: date, text: text, raw: raw == text ? nil : raw)
        guard let new = add(entry, in: directory) else { return nil }
        // 書けてから前の記録を消す。日時が変わるので、ファイル名も変わる
        if let old, old != new { try? FileManager.default.removeItem(at: directory.appendingPathComponent(old)) }
        prune(in: directory)
        return entry.id
    }

    /// 聞き取ったが、まだ入力していない文を残す（#231）。入力されないまま破棄・期限切れになっても、履歴で拾えるようにする。
    /// 集計は、入力したときに `record` で数える。`id` があれば同じ記録を書き換え、その記録を人が消していたら何もしない
    static func hold(_ id: UUID?, text: String, raw: String, at date: Date) -> UUID? {
        guard !text.isEmpty, isEnabled, let directory = directory() else { return id }
        let raw = raw == text ? nil : raw
        if let id {
            guard let old = find(id, in: directory), old.entry.text != text || old.entry.raw != raw else { return id }
            write(HistoryEntry(id: id, date: old.entry.date, text: text, raw: raw, isHeld: true), to: old.url)
            return id
        }
        let entry = HistoryEntry(id: UUID(), date: date, text: text, raw: raw, isHeld: true)
        guard add(entry, in: directory) != nil else { return nil }
        prune(in: directory)
        return entry.id
    }

    static func contains(_ id: UUID) -> Bool {
        directory().flatMap { fileName(of: id, in: $0) } != nil
    }

    /// 「認識結果に戻す」や別のモードでの入れ直しで入力欄の文を置き換えたとき、記録も合わせる
    static func replace(_ id: UUID?, from old: String, to text: String, raw: String) {
        addToStats(characters: text.count - old.count, at: Date(), counted: false)
        guard let id, let directory = directory(), let old = find(id, in: directory) else { return }
        write(HistoryEntry(id: id, date: old.entry.date, text: text, raw: raw == text ? nil : raw), to: old.url)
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

    /// 単語帳に使う文。まだ入力していない文の語は、登録も固有名詞の判定の送信もしない
    static func enteredTexts(in entries: [HistoryEntry]) -> [String] {
        entries.filter { $0.isHeld != true }.map(\.text)
    }

    static func delete(_ id: UUID) {
        guard let directory = directory() else { return }
        for name in fileNames(in: directory) where name.contains(id.uuidString) {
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

    private static func fileName(of id: UUID, in directory: URL) -> String? {
        fileNames(in: directory).first { $0.contains(id.uuidString) }
    }

    private static func find(_ id: UUID, in directory: URL) -> (entry: HistoryEntry, url: URL)? {
        guard let name = fileName(of: id, in: directory) else { return nil }
        let url = directory.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url),
              let entry = try? JSONDecoder().decode(HistoryEntry.self, from: data) else { return nil }
        return (entry, url)
    }

    /// 新しいファイルに書き、その名前を返す
    private static func add(_ entry: HistoryEntry, in directory: URL) -> String? {
        guard BackupExclusion.apply(to: directory) else { return nil }
        let name = "\(Int64(entry.date.timeIntervalSince1970 * 1000))-\(entry.id.uuidString).json"
        return write(entry, to: directory.appendingPathComponent(name)) ? name : nil
    }

    @discardableResult
    private static func write(_ entry: HistoryEntry, to url: URL) -> Bool {
        do {
            try JSONEncoder().encode(entry)
                .write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            SharedLog.add("history", "履歴を保存できませんでした: \(error.localizedDescription)")
            return false
        }
    }

    private static func prune(in directory: URL) {
        let names = fileNames(in: directory)
        guard names.count > limit else { return }
        for name in names.prefix(names.count - limit) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}
