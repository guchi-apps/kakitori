import Foundation
import os

/// 本体アプリとキーボード拡張で共有する App Group。
enum AppGroup {
    /// Info.plist の AppGroupID（project.yml の BUNDLE_PREFIX から生成される）
    static let id: String =
        Bundle.main.object(forInfoDictionaryKey: "AppGroupID") as? String ?? ""

    /// フルアクセスが無いキーボードでは nil になることがある
    static var defaults: UserDefaults? { UserDefaults(suiteName: id) }
}

/// キーボードの話すボタンの使い方。本体アプリで選び、キーボードが読む
enum TalkMode: String {
    /// タップで開始し、もう一度タップで停止する
    case tap
    /// 押している間だけ録音する
    case hold

    private static let key = "talkMode"

    static var current: TalkMode {
        get { AppGroup.defaults?.string(forKey: key).flatMap(TalkMode.init) ?? .tap }
        set { AppGroup.defaults?.set(newValue.rawValue, forKey: key) }
    }
}

/// 認識結果を AI で整えてから入力するか。本体アプリで切り替え、キーボードが読む。
/// オンでも、選んだ AI（`AIProvider`）の準備ができていなければ整えない
enum PolishSetting {
    private static let key = "polishEnabled"

    static var isEnabled: Bool {
        get { AppGroup.defaults?.object(forKey: key) as? Bool ?? true }
        set { AppGroup.defaults?.set(newValue, forKey: key) }
    }
}

/// 録音中も、話の切れ目ごとに整えた文をキーボードの帯に出すか（#195）。整形がオンのときだけ効く。
/// 本体アプリで切り替え、キーボードが読む
enum LivePolishSetting {
    private static let key = "livePolishEnabled"

    static var isEnabled: Bool {
        get { AppGroup.defaults?.object(forKey: key) as? Bool ?? true }
        set { AppGroup.defaults?.set(newValue, forKey: key) }
    }
}

/// かなの手入力で、打っている途中から変換後の表記を出し、前の文節から自動で確定するか（#204）。
/// 本体アプリで切り替え、キーボードが読む
enum LiveConversionSetting {
    private static let key = "liveConversionEnabled"

    static var isEnabled: Bool {
        get { AppGroup.defaults?.object(forKey: key) as? Bool ?? true }
        set { AppGroup.defaults?.set(newValue, forKey: key) }
    }
}

/// かなの手入力で前の文に合う漢字を選ぶ、端末内のニューラル変換（zenz）の重み（#248・試験中）。
/// 拡張のメモリに収まるかを測る間だけ選べるようにしている。本体アプリで切り替え、キーボードが読む
enum NeuralKanaModel: String {
    case off, xsmall, small

    private static let key = "neuralKanaModel"
    /// 読み込みの途中で止められた重み。キーボードが書き、本体アプリで選び直すと消える
    private static let crashedKey = "neuralKanaCrashed"

    static var current: NeuralKanaModel {
        get { AppGroup.defaults?.string(forKey: key).flatMap(NeuralKanaModel.init) ?? .off }
        set {
            AppGroup.defaults?.set(newValue.rawValue, forKey: key)
            crashed = nil
        }
    }

    static var crashed: NeuralKanaModel? {
        get { AppGroup.defaults?.string(forKey: crashedKey).flatMap(NeuralKanaModel.init) }
        set { AppGroup.defaults?.set(newValue?.rawValue, forKey: crashedKey) }
    }
}

/// このプロセスのメモリ。ニューラル変換が拡張の上限に収まるかを、共有ログで確かめる
enum MemoryUsage {
    /// iOS がこのプロセスに、あとどれだけ許すか（MB）
    static var available: Int { os_proc_available_memory() / 1_048_576 }

    static var footprint: Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : 0
    }

    static var summary: String { "使用 \(footprint) MB・空き \(available) MB" }
}

/// キーボードが使われたか。キーボードを追加済みかを直接調べる公式の方法が無いので、
/// フルアクセスありで開かれたときにキーボードが印を付け、本体アプリが「準備」の表示に使う
enum KeyboardUsage {
    private static let key = "keyboardLastSeen"

    static var lastSeen: Date? {
        get { AppGroup.defaults?.object(forKey: key) as? Date }
        set { AppGroup.defaults?.set(newValue, forKey: key) }
    }
}

/// 本体アプリで「試し書き」を開いているかの印。開いている間に話した・打った内容は、キーボードが記録しない。
/// キーボードは入力先の画面を判別できないので、本体アプリが時刻を書き続ける。アプリが落ちても数秒で切れる
enum TestTyping {
    private static let key = "testTypingAt"
    /// 本体アプリが印を書き直す間隔
    static let interval: TimeInterval = 2
    private static let lifetime: TimeInterval = 5

    static var isActive: Bool {
        guard let date = AppGroup.defaults?.object(forKey: key) as? Date else { return false }
        return abs(date.timeIntervalSinceNow) < lifetime
    }

    static func mark() { AppGroup.defaults?.set(Date(), forKey: key) }

    static func clear() { AppGroup.defaults?.removeObject(forKey: key) }
}

/// 話した内容や打った語を置くフォルダを、iCloud などのバックアップに載せない
enum BackupExclusion {
    /// フォルダを作ったときに限らず、書き込むたびに呼ぶ。前に設定だけが失敗していても、ここで直る。
    /// false のときは書き込まない
    static func apply(to directory: URL) -> Bool {
        var directory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
            try directory.setResourceValues(values)
            return true
        } catch {
            SharedLog.add("backup", "バックアップ対象外にできませんでした: \(error.localizedDescription)")
            return false
        }
    }
}

/// 両プロセスから書き込める共有ログ（最新80行）
enum SharedLog {
    private static let key = "log"
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    static func add(_ who: String, _ message: String) {
        let line = "\(formatter.string(from: Date())) [\(who)] \(message)"
        print(line)
        guard let d = AppGroup.defaults else { return }
        var lines = d.stringArray(forKey: key) ?? []
        lines.append(line)
        d.set(Array(lines.suffix(80)), forKey: key)
    }

    static var lines: [String] { AppGroup.defaults?.stringArray(forKey: key) ?? [] }

    static func clear() { AppGroup.defaults?.removeObject(forKey: key) }
}
