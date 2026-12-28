import Foundation

/// 聞き取って、まだ入力していない文。キーボードの画面は開き直すたびに作り直されうるので、拡張の中のファイルに保存する。
/// 本文は端末の外へ出さず、ログにも残さない。入力か破棄で消し、放置したものは `lifetime` を過ぎた次の読み出しで消す。
/// 入力されなくても履歴で拾えるように、録音が終わったとき・画面を出したとき・期限切れで消す前に `archive` で履歴へ写す（#231）
struct DictationDraft: Codable {
    /// この時間内に開き直せば、聞き取りを自動で再開する
    static let resumeLimit: TimeInterval = 5 * 60
    private static let lifetime: TimeInterval = 24 * 60 * 60

    /// 録音 1 回ごとの番号。前の録音の遅れた結果で、新しい録音の文を書き換えないために比べる
    private(set) var id = UUID()
    /// 認識結果（単語帳と整形をかける前）
    var raw: String
    /// 整形まで済んだが、入力先が変わって入れなかった文
    var text: String?
    /// `text` を整えたモード
    var mode: PolishMode?
    /// 試し書きで話し始めた文。入力しても履歴と集計に残さない（#101）
    var isTest = false
    /// ボタンで止めていない。開き直したら聞き取りを再開する
    var isListening = true
    var savedAt = Date()
    /// 履歴に写した記録の ID。入力したときに同じ記録を書き換え、破棄したら消す
    var historyID: UUID?
    /// 「コピー」で取り出した。使った文なので、破棄しても履歴からは消さない
    var isCopied: Bool?

    var canResume: Bool {
        isListening && Date().timeIntervalSince(savedAt) < Self.resumeLimit
    }

    static var current: DictationDraft? {
        guard let url = fileURL, let data = try? Data(contentsOf: url),
              let draft = try? JSONDecoder().decode(DictationDraft.self, from: data) else { return nil }
        guard Date().timeIntervalSince(draft.savedAt) < lifetime else {
            _ = draft.addToHistory()
            remove()
            return nil
        }
        return draft
    }

    /// 保存されているのが `id` の録音の文のときだけ、履歴へ写す
    static func archive(_ id: UUID?) {
        guard let draft = current, draft.id == id, let historyID = draft.addToHistory(),
              historyID != draft.historyID else { return }
        update(id) { $0.historyID = historyID }
    }

    /// 試し書きの文は残さない。入力するときと同じく、整形していない文は単語帳で直す
    private func addToHistory() -> UUID? {
        guard !isTest, !raw.isEmpty else { return nil }
        return InputHistory.hold(historyID, text: text ?? WordDictionary.apply(raw, words: WordDictionary.words),
                                 raw: raw, at: savedAt)
    }

    func save() {
        guard let url = Self.fileURL, BackupExclusion.apply(to: url.deletingLastPathComponent()),
              let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// 保存されているのが `id` の録音の文のときだけ書き換える。
    /// 文が空でも消さない（止めた直後に確定結果が届くことがある。空の文は画面に出ない）
    static func update(_ id: UUID?, _ change: (inout DictationDraft) -> Void) {
        guard var draft = current, draft.id == id else { return }
        change(&draft)
        draft.save()
    }

    /// 保存されているのが `id` の録音の文のときだけ消す
    static func remove(_ id: UUID?) {
        guard current?.id == id else { return }
        remove()
    }

    static func remove() {
        guard let url = fileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - ファイル

    private static var fileURL: URL? {
        directory?.appendingPathComponent("draft.json")
    }

    /// 話した内容を iCloud などのバックアップに載せないために、専用のフォルダを対象外にしてその中に置く
    static var directory: URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        let directory = support.appendingPathComponent("Draft", isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) {
            do {
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true,
                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            } catch {
                SharedLog.add("web", "保持する文の置き場所を作れませんでした: \(error.localizedDescription)")
                return nil
            }
        }
        return directory
    }
}
