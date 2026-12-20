import Foundation

/// 本体アプリとキーボード拡張で共有する定数とヘルパー。
/// 通信は App Group の UserDefaults（データ）と Darwin Notification（合図）で行う。
enum PoC {
    /// Info.plist の AppGroupID（project.yml の BUNDLE_PREFIX から生成される）
    static let appGroupID: String =
        Bundle.main.object(forInfoDictionaryKey: "AppGroupID") as? String ?? ""

    static let urlScheme = "typelesspoc"

    /// フルアクセスが無いキーボードでは nil になることがある
    static var defaults: UserDefaults? { UserDefaults(suiteName: appGroupID) }

    /// キーボード → アプリ / アプリ → キーボード の合図
    enum Note: String {
        case start = "typelesspoc.note.start"            // 録音開始
        case stop = "typelesspoc.note.stop"              // 録音停止 → 文字起こし
        case stateChanged = "typelesspoc.note.state"     // アプリの状態が変わった
    }

    enum Key {
        static let state = "state"            // HostState.rawValue
        static let heartbeat = "heartbeat"    // アプリが生きている証拠（1秒ごとに更新）
        static let resultText = "resultText"
        static let resultID = "resultID"
        static let log = "log"
    }

    /// heartbeat がこの秒数以内なら「アプリはバックグラウンドで生きている」とみなす
    static let heartbeatTimeout: TimeInterval = 2.5

    static var isHostAlive: Bool {
        guard let last = defaults?.double(forKey: Key.heartbeat), last > 0 else { return false }
        return Date().timeIntervalSince1970 - last < heartbeatTimeout
    }

    static var hostState: HostState {
        guard isHostAlive else { return .notRunning }
        return HostState(rawValue: defaults?.string(forKey: Key.state) ?? "") ?? .notRunning
    }
}

enum HostState: String {
    case notRunning   // アプリが動いていない（またはサスペンド済み）
    case standby      // バックグラウンドで待機中（マイクは使っていない想定）
    case recording
    case transcribing
    case error

    var label: String {
        switch self {
        case .notRunning: return "アプリ停止中（タップでアプリを起動）"
        case .standby: return "待機中"
        case .recording: return "● 録音中（タップで停止）"
        case .transcribing: return "文字起こし中…"
        case .error: return "エラー（ログを確認）"
        }
    }
}

/// 両プロセスから書き込める共有ログ（最新80行）
enum SharedLog {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    static func add(_ who: String, _ message: String) {
        let line = "\(formatter.string(from: Date())) [\(who)] \(message)"
        print(line)
        guard let d = PoC.defaults else { return }
        var lines = d.stringArray(forKey: PoC.Key.log) ?? []
        lines.append(line)
        d.set(Array(lines.suffix(80)), forKey: PoC.Key.log)
    }

    static var lines: [String] { PoC.defaults?.stringArray(forKey: PoC.Key.log) ?? [] }

    static func clear() { PoC.defaults?.removeObject(forKey: PoC.Key.log) }
}

/// Darwin Notification（プロセス間の合図。データは運べないので UserDefaults と併用）
final class DarwinNotifier {
    static func post(_ note: PoC.Note) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(note.rawValue as CFString), nil, nil, true)
    }

    private var handlers: [String: () -> Void] = [:]

    func observe(_ note: PoC.Note, handler: @escaping () -> Void) {
        handlers[note.rawValue] = handler
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            observer,
            { _, observer, name, _, _ in
                guard let observer, let name else { return }
                let me = Unmanaged<DarwinNotifier>.fromOpaque(observer).takeUnretainedValue()
                let key = name.rawValue as String
                DispatchQueue.main.async { me.handlers[key]?() }
            },
            note.rawValue as CFString, nil, .deliverImmediately)
    }

    deinit {
        CFNotificationCenterRemoveEveryObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque())
    }
}
