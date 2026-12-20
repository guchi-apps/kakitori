import AVFoundation
import Speech

/// 録音はキーボード内（Keyboard/WebAudioCapture.swift）で行うが、権限はこのアプリで取ったものが使われる。
enum Permissions {
    static func request() {
        AVAudioApplication.requestRecordPermission { ok in
            SharedLog.add("app", "マイク権限: \(ok ? "許可" : "拒否")")
        }
        SFSpeechRecognizer.requestAuthorization { status in
            SharedLog.add("app", "音声認識権限: \(status == .authorized ? "許可" : "未許可(\(status.rawValue))")")
        }
    }
}
