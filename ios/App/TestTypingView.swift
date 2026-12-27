import SwiftUI

/// キーボードを試すための画面。「改行」で確定した文が入力欄の下へ積まれる。
/// 内容は保存しない。開いている間は印（`TestTyping`）を書き、キーボードにも記録させない
struct TestTypingView: View {
    private struct Line: Identifiable {
        let id = UUID()
        let text: String
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var draft = ""
    /// 新しい順
    @State private var lines: [Line] = []
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    // 縦に伸びる欄は「改行」がそのまま入るので、キーボードを閉じずに確定できる
                    TextField("検索条件などを打ってみる", text: $draft, axis: .vertical)
                        .focused($focused)
                        .foregroundStyle(Theme.ink)
                        .card(padding: 13)
                        .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Theme.accent, lineWidth: 1.5))
                        .padding(.bottom, 4)

                    if lines.isEmpty {
                        Text("打った文がここに積まれていきます。\nこの画面の内容は保存しません。")
                            .font(Theme.font(.footnote))
                            .foregroundStyle(Theme.subtext)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 32)
                    }
                    ForEach(lines) { line in
                        Text(line.text)
                            .foregroundStyle(Theme.ink)
                            .card(padding: 11)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            }
            .themedSubpage("試し書き")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !lines.isEmpty { Button("すべて消す") { lines = [] } }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
        .tint(Theme.tint)
        .onAppear { focused = true }
        .onChange(of: draft) { _, text in stack(text) }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return TestTyping.clear() }
            while !Task.isCancelled {
                TestTyping.mark()
                try? await Task.sleep(for: .seconds(TestTyping.interval))
            }
        }
        .onDisappear { TestTyping.clear() }
    }

    /// 改行が入ったら、そこまでを 1 行ずつ積んで、残りを入力欄に置く
    private func stack(_ text: String) {
        var parts = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 1 else { return }
        let rest = parts.removeLast()
        for part in parts where !part.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.insert(Line(text: part), at: 0)
        }
        draft = rest
    }
}
