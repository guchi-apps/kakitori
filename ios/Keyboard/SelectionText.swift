/// 長い選択の扱い（#287）。長い選択では `selectedText` が全文を返さず、最初の一文と最後の一文だけが届く（#228 の実測）。
/// 文の区切りがある選択は断片と区別できないので、コピーされた全文を使う
enum SelectionText {
    /// 迷ったら区切りとみなして、コピーを求める側に倒す
    private static let terminators: Set<Character> = ["。", "．", "｡", ".", "！", "？", "!", "?", "…", "‥", "‼", "⁇", "⁈", "⁉"]

    /// 末尾のほかに区切りが無ければ、全文が届いたとみなす
    static func isSingleSentence(_ text: String) -> Bool {
        var body = Array(text.drop(while: \.isWhitespace))
        while let last = body.last, last.isWhitespace || terminators.contains(last) { body.removeLast() }
        return !body.indices.contains { index in
            let character = body[index]
            if terminators.contains(character) || character.isNewline || character == "\t" { return true }
            guard character.isWhitespace, index > 0, index + 1 < body.count else { return false }
            // 断片は半角空白2つでつないで届くことがある。末尾の「.」が落ちるかもしれないので、前後の文字は問わない（#328）
            if body[index + 1].isWhitespace { return true }
            // 空白1つでつないで届くかもしれない。英語の語の間と区別するため、日本語どうしの間だけを見る
            return !body[index - 1].isASCII && !body[index + 1].isASCII
        }
    }

    /// `copied` が、届いた文 `delivered` の全文とみなせるか。先頭と末尾が一致すればよく、
    /// 最初の一文と最後の一文の間だけは、空白の並びか、文字・数字でない 1 文字なら違ってよい
    static func isFullText(_ copied: String, of delivered: String) -> Bool {
        // 改行の文字はアプリとクリップボードで違うことがあるので、そろえて比べる
        func normalized(_ text: String) -> [Character] { text.map { $0.isNewline ? "\n" : $0 } }
        let full = normalized(copied)
        let part = normalized(delivered)
        guard full.count >= part.count else { return false }
        let head = zip(part, full).prefix { $0 == $1 }.count
        if head == part.count, full.count == part.count { return true }
        let tail = zip(part.reversed(), full.reversed()).prefix { $0 == $1 }.count
        guard head > 0, tail > 0 else { return false }
        if head + tail >= part.count { return true }
        let joint = part[head..<(part.count - tail)]
        if joint.allSatisfy(\.isWhitespace) { return true }
        return joint.count == 1 && joint.allSatisfy { !$0.isLetter && !$0.isNumber }
    }
}
