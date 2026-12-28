import SwiftUI

/// 移動中も録音する方式（#160・試験中）の開始と停止
struct AppRecordingView: View {
    @Bindable private var recorder = AppRecorder.shared
    @State private var kind = PiPController.shared.kind

    var body: some View {
        Form {
            Section {
                Picker("小窓の種類", selection: $kind) {
                    ForEach(PiPController.Kind.allCases) { Text($0.label).tag($0) }
                }
                .disabled(recorder.isStandingBy)
                LabeledContent("状態", value: recorder.isRecording ? "録音中" : recorder.isStandingBy ? "待機中" : "停止中")
                if recorder.isStandingBy {
                    Button("待機を終える", role: .destructive) { recorder.turnOff() }
                } else {
                    Button("待機を始める") { recorder.startStandby() }
                }
                Toggle("待機中も録音用の設定にする", isOn: $recorder.keepsRecordingSession)
                if recorder.switchFailed {
                    Text("前回、待機中にマイクを開けず、待機を終えました。続くときは「待機中も録音用の設定にする」をオンにしてください。")
                        .foregroundStyle(Theme.danger)
                }
                if let message = recorder.message {
                    Text(message).foregroundStyle(Theme.danger)
                }
            } footer: {
                Text("一度待機を始めると、次からは kakitori を開くだけで待機します。iPhone を再起動した後や、kakitori を終了させた後は、一度開いてください。待機中は、別のアプリや入力欄へ移っても録音が続きます。Bluetooth のマイクは使いません（イヤホンなどをつないでいても、通常は iPhone のマイクで録ります）。録音中はほかの音楽が小さくなり、聞こえ方も変わることがあります。「待機中も録音用の設定にする」は、待機中に話しても録音が始まらないときだけオンにしてください。オンの間は、待機しているだけで音楽が通話のような音になることがあります。「動画」の小窓は画面の端へ寄せて隠せます。閉じると待機も終わります。YouTube などの小窓に替わったときも待機は終わります（録音中なら、その録音が終わってから）。そのあとは、一度 kakitori を開くまで、移っている間の声は入りません。").font(Theme.font(.footnote))
            }
            .listRowBackground(Theme.card)
        }
        .onChange(of: kind) { _, new in PiPController.shared.kind = new }
        .tint(Theme.tint)
        .themedSubpage("移動中も録音（試験中）")
    }
}
