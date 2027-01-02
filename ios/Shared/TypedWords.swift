import Foundation

/// 手で打って確定した語と回数。単語帳の候補にだけ使う。キーボードが書き、本体アプリが読む・消す。
///
/// 打った文は残さず、語と回数だけを持つ（読み・日時・打った順の前後は持たない）。
/// この端末の App Group の中だけに置き、バックアップ対象外にする。共有ログには語を書かない。
/// パスワードらしい並び（`isPasswordLike`）は数えず、前に保存した分も読むときにファイルから消す（#366・#372）。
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
        guard InputHistory.isEnabled, !found.isEmpty, let url = fileURL(),
              BackupExclusion.apply(to: url.deletingLastPathComponent()) else { return }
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
        save(Array(entries.prefix(limit)), to: url)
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
        // 記号の前後の切れ端を拾わないように、分ける前の半角のひとかたまりで除く
        let text = text.split(whereSeparator: { !isHalfWidth($0) || $0 == " " })
            .filter { isPasswordLike($0) }
            .reduce(text) { $0.replacingOccurrences(of: $1, with: " ") }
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

    private static func isHalfWidth(_ character: Character) -> Bool {
        character.asciiValue.map { (0x20...0x7E).contains($0) } ?? false
    }

    /// 前後の句読点や括弧を除いた並びが、途中に記号を持つか、英字と数字の混じる 6 文字以上。
    /// `'` と `-` は「don't」「e-mail」のためにふつうの文字とみなし、末尾の `+` `#` は「C++」「C#」のために残す
    private static func isPasswordLike(_ run: Substring) -> Bool {
        let leading = ".,!?;:\"'()[]{}<>#@-"
        let trailing = ".,!?;:\"'()[]{}<>-"
        var core = run.drop(while: leading.contains)
        while let last = core.last, trailing.contains(last) { core = core.dropLast() }
        if core.count >= 6, core.contains(where: \.isLetter), core.contains(where: \.isNumber) { return true }
        let isPlain = { (character: Character) in character.isLetter || character.isNumber || "'-".contains(character) }
        // 後ろにも文字がある記号だけを「途中」とする
        return core.reversed().drop { !isPlain($0) }.contains { !isPlain($0) }
    }

    private static func load(from url: URL) -> [Entry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let entries = (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
        let kept = entries.filter { !isPasswordLike($0.word[...]) }
        // 次の保存を待つとファイルに残り続けるので、除いた時点で書き直す
        if kept.count < entries.count { save(kept, to: url) }
        return kept
    }

    private static func save(_ entries: [Entry], to url: URL) {
        do {
            try JSONEncoder().encode(entries)
                .write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            SharedLog.add("typed", "打った語を保存できませんでした: \(error.localizedDescription)")
        }
    }

    /// フルアクセスの無いキーボードでは App Group に届かず nil になる
    private static func fileURL() -> URL? {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.id)
        else { return nil }
        // ファイルは置き換えるたびに属性が戻るので、フォルダごとバックアップから外す
        let directory = container.appendingPathComponent("TypedWords", isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) {
            do {
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true,
                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            } catch {
                SharedLog.add("typed", "打った語の置き場所を作れませんでした: \(error.localizedDescription)")
                return nil
            }
        }
        return directory.appendingPathComponent("words.json")
    }
}
