import SwiftUI

/// ホーム・履歴・AI・設定の 4 画面。下のタブは iOS 26 の標準（リキッドグラス）
struct ContentView: View {
    @State private var state = AppState()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: $state.tab) {
            Tab("ホーム", systemImage: "house", value: AppTab.home) {
                NavigationStack { HomeView() }
            }
            Tab("履歴", systemImage: "clock", value: AppTab.history) {
                NavigationStack { HistoryView() }
            }
            Tab("AI", systemImage: "chart.bar", value: AppTab.ai) {
                NavigationStack { AIView() }
            }
            Tab("設定", systemImage: "slider.horizontal.3", value: AppTab.settings) {
                NavigationStack { SettingsView() }
            }
        }
        .tint(Theme.tint)
        // 小窓（PiP）は画面に載っているビューからしか始められないので、どの画面でも見えない大きさで置いておく
        .overlay(alignment: .topLeading) {
            PiPSourceView().frame(width: 32, height: 18).opacity(0.02).allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .environment(state)
        // キーボードは別のプロセスで履歴と集計を書く。前面に戻るたびに読み直す
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                AppRecorder.shared.resumeStandbyIfWanted()
                Task { await state.reload() }
            }
        }
    }
}
