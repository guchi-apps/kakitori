import Foundation

/// 聞き取って、まだ入力していない文。キーボードの画面は開き直すたびに作り直されうるので、拡張の中に保存する。
/// 本文は端末の外へ出さず、ログにも残さない。入力か破棄で消し、放置したものは `lifetime` を過ぎた次の読み出しで消す
struct DictationDraft: Codable {
    /// この時間内に開き直せば、聞き取りを自動で再開する
    static let resumeLimit: TimeInterval = 5 * 60
    private static let lifetime: TimeInterval = 24 * 60 * 60
    private static let key = "dictationDraft"

    /// 録音 1 回ごとの番号。前の録音の遅れた結果で、新しい録音の文を書き換えないために比べる
    private(set) var id = UUID()
    /// 認識結果（単語帳と整形をかける前）
    var raw: String
    /// 整形まで済んだが、入力先が変わって入れなかった文
    var text: String?
    /// ボタンで止めていない。開き直したら聞き取りを再開する
    var isListening = true
    var savedAt = Date()

    var canResume: Bool {
        isListening && Date().timeIntervalSince(savedAt) < Self.resumeLimit
    }

    static var current: DictationDraft? {
        guard let data = UserDefaults.standard.data(forKey: key),
              let draft = try? JSONDecoder().decode(DictationDraft.self, from: data) else { return nil }
        guard Date().timeIntervalSince(draft.savedAt) < lifetime else {
            remove()
            return nil
        }
        return draft
    }

    func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    /// 保存されているのが `id` の録音の文のときだけ書き換える。
    /// 文が空でも消さない（止めた直後に確定結果が届くことがある。空の文は画面に出ない）
    static func update(_ id: UUID?, _ change: (inout DictationDraft) -> Void) {
        guard var draft = current, draft.id == id else { return }
        change(&draft)
        draft.save()
    }

    static func remove() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}
