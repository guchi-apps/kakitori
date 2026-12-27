import Foundation

/// 直前の音声入力。入力欄にカーソルが当たっていないと文がどこにも入らないので、キーボードからコピーできるように持つ（#168）。
/// キーボードを開き直しても使えるように拡張の中のファイルに保存する。`lifetime` を過ぎたら次の読み出しで消し、
/// 次の音声入力で置き換える。
/// 「入力した文を残す」がオフでも持つ（設定画面に説明がある）。本文は端末の外へ出さず、ログにも残さない
struct LastInput: Codable {
    static let lifetime: TimeInterval = 10 * 60

    var text: String
    var savedAt = Date()

    var isExpired: Bool { Date().timeIntervalSince(savedAt) >= Self.lifetime }

    static func load() -> LastInput? {
        guard let url = fileURL, let data = try? Data(contentsOf: url),
              let input = try? JSONDecoder().decode(LastInput.self, from: data) else { return nil }
        guard !input.isExpired else {
            remove()
            return nil
        }
        return input
    }

    func save() {
        guard let url = Self.fileURL, BackupExclusion.apply(to: url.deletingLastPathComponent()),
              let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func remove() {
        guard let url = fileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// まだ入力していない文（`DictationDraft`）と同じ、バックアップに載せないフォルダに置く
    private static var fileURL: URL? {
        DictationDraft.directory?.appendingPathComponent("last-input.json")
    }
}
