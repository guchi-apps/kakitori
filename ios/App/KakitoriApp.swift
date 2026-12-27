import SwiftUI

@main
struct KakitoriApp: App {
    init() {
        Theme.applyBarFonts()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                // 書体を指定していない文字も LINE Seed JP にする
                .environment(\.font, Theme.font(.body))
        }
    }
}
