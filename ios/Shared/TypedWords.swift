import Foundation

/// 手で打って確定した語と回数。単語帳の候補にだけ使う。キーボードが書き、本体アプリが読む・消す。
///
/// 打った文は残さず、語と回数だけを持つ（読み・日時・打った順の前後は持たない）。
/// この端末の App Group の中だけに置き、バックアップ対象外にする。共有ログには語を書かない。
/// 本体アプリの「入力した文を残す」がオフの間は数えない
enum TypedWords {
    private struct Entry: Codable {
        let word: String
        var count: Int
    }

    /// 持つ語の上限。超えたら長く打っていない語から消す
    private static let limit = 300
    private static let maximumLength = 30

    /// 2 文字以上の漢字・カタカナの並びか、英字で始まる語。ひらがな（助詞など）は拾わない
    private static let pattern = try! NSRegularExpression(
        pattern: "[\\p{Han}々ァ-ヴー]{2,}|[A-Za-z][A-Za-z0-9+#.-]*[A-Za-z0-9+#]")

    /// 確定した文字列に含まれる語を数える
    static func record(_ text: String) {
        let found = words(in: text)
        guard InputHistory.isEnabled, !found.isEmpty, let url = fileURL() else { return }
        var entries = load(from: url)
        for word in found {
            var entry = Entry(word: word, count: 0)
            if let index = entries.firstIndex(where: { $0.word == word }) {
                entry = entries.remove(at: index)
            }
            entry.count += 1
            // 先頭ほど最近打った語
            entries.insert(entry, at: 0)
        }
        do {
            try JSONEncoder().encode(Array(entries.prefix(limit)))
                .write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            SharedLog.add("typed", "打った語を保存できませんでした: \(error.localizedDescription)")
        }
    }

    /// 語ごとの回数
    static var counts: [String: Int] {
        guard let url = fileURL() else { return [:] }
        return Dictionary(load(from: url).map { ($0.word, $0.count) }, uniquingKeysWith: +)
    }

    static func deleteAll() {
        guard let url = fileURL() else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func words(in text: String) -> [String] {
        let range = NSRange(text.startIndex..., in: text)
        return pattern.matches(in: text, range: range).compactMap { match in
            guard let found = Range(match.range, in: text) else { return nil }
            let word = String(text[found])
            guard word.count <= maximumLength, !word.hasPrefix("ー") else { return nil }
            // カタカナだけの語は、音声入力の候補と同じく 3 文字以上
            let isKatakana = word.unicodeScalars.allSatisfy { (0x30A1...0x30FC).contains($0.value) }
            return isKatakana && word.count < 3 ? nil : word
        }
    }

    private static func load(from url: URL) -> [Entry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    /// フルアクセスの無いキーボードでは App Group に届かず nil になる
    private static func fileURL() -> URL? {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.id)
        else { return nil }
        // ファイルは置き換えるたびに属性が戻るので、フォルダごとバックアップから外す
        var directory = container.appendingPathComponent("TypedWords", isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) {
            do {
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true,
                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try directory.setResourceValues(values)
            } catch {
                SharedLog.add("typed", "打った語の置き場所を作れませんでした: \(error.localizedDescription)")
                return nil
            }
        }
        return directory.appendingPathComponent("words.json")
    }
}
