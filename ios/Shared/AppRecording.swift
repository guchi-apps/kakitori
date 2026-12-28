import Foundation

/// 本体アプリで録音するとき（#160。別のアプリへ移っても録音を続けるための試験中の方式）の、
/// 本体アプリとキーボードの受け渡し。合図は Darwin Notification、中身は App Group に置く。
/// 本体アプリが待機している間だけ、キーボードはこの方式を使う
enum AppRecording {
    enum Signal: String {
        /// `update` は本体アプリからキーボードへ、状態を書いたことを知らせる
        case start, stop, update
        var name: CFString { "com.guchi.kakitori.apprecording.\(rawValue)" as CFString }

        func post() {
            CFNotificationCenterPostNotification(
                CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name), nil, nil, true)
        }
    }

    struct State: Codable {
        enum Phase: String, Codable { case recording, finalizing, done }
        /// 録音 1 回ごとの番号。キーボードが決める
        var id: UUID
        var phase: Phase
        var text = ""
        var level: Float = 0
        var notice: String?
        var savedAt = Date()
    }

    private static let heartbeatKey = "appRecordingHeartbeat"
    private static let wantedKey = "appRecordingWanted"
    private static let requestKey = "appRecordingRequest"
    private static let requestedAtKey = "appRecordingRequestedAt"
    private static let stopKey = "appRecordingStop"

    /// 開始を依頼してから、キーボードが応答を待つ長さ。これを過ぎた依頼は無効
    static let responseLimit: TimeInterval = 3

    // MARK: - 本体アプリが待機しているか

    static var isAvailable: Bool {
        guard let date = AppGroup.defaults?.object(forKey: heartbeatKey) as? Date else { return false }
        return abs(date.timeIntervalSinceNow) < 3
    }

    static func beat() { AppGroup.defaults?.set(Date(), forKey: heartbeatKey) }

    static func stopBeating() { AppGroup.defaults?.removeObject(forKey: heartbeatKey) }

    /// 利用者が待機を始めて、まだ「待機を終える」を押していない。本体アプリは終了させられると何も書けないので、
    /// 止まったことではなく、待機していてほしいことを残す
    static var isWanted: Bool {
        get { AppGroup.defaults?.bool(forKey: wantedKey) ?? false }
        set { AppGroup.defaults?.set(newValue, forKey: wantedKey) }
    }

    /// 待機しているはずなのに止まっている（ほかの小窓に替わった・終了した・再起動した）。
    /// キーボードだけの録音になるので、アプリを移っている間の声は入らない
    static var isLapsed: Bool { isWanted && !isAvailable }

    // MARK: - 開始と停止の依頼
    // Darwin Notification は中身も送り元も持たないので、どの録音への合図かは App Group の番号で決める

    static func requestStart(_ id: UUID) {
        AppGroup.defaults?.set(id.uuidString, forKey: requestKey)
        AppGroup.defaults?.set(Date(), forKey: requestedAtKey)
        Signal.start.post()
    }

    /// 本体アプリが開始の依頼を受け取る。受け取った依頼は消すので、合図だけがもう一度届いても録音は始まらない
    static func takeStartRequest() -> UUID? {
        defer { removeStartRequest() }
        guard let date = AppGroup.defaults?.object(forKey: requestedAtKey) as? Date,
              abs(date.timeIntervalSinceNow) < responseLimit else { return nil }
        return AppGroup.defaults?.string(forKey: requestKey).flatMap(UUID.init)
    }

    static func requestStop(_ id: UUID) {
        AppGroup.defaults?.set(id.uuidString, forKey: stopKey)
        Signal.stop.post()
    }

    static var stopID: UUID? { AppGroup.defaults?.string(forKey: stopKey).flatMap(UUID.init) }

    /// この録音はもう追わない。まだ始まっていなければ依頼を取り下げ、始まっていれば止める
    static func cancel(_ id: UUID) {
        if AppGroup.defaults?.string(forKey: requestKey) == id.uuidString { removeStartRequest() }
        requestStop(id)
    }

    private static func removeStartRequest() {
        AppGroup.defaults?.removeObject(forKey: requestKey)
        AppGroup.defaults?.removeObject(forKey: requestedAtKey)
    }

    // MARK: - 状態（認識結果を含むので、バックアップ対象外のファイルに置き、受け取ったら消す）

    private static var fileURL: URL? {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.id)
        else { return nil }
        let directory = container.appendingPathComponent("AppRecording", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("state.json")
    }

    static var state: State? {
        guard let url = fileURL, let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(State.self, from: data) else { return nil }
        guard Date().timeIntervalSince(state.savedAt) < 24 * 60 * 60 else {
            clear()
            return nil
        }
        return state
    }

    static func save(_ state: State) {
        var state = state
        state.savedAt = Date()
        guard let url = fileURL, BackupExclusion.apply(to: url.deletingLastPathComponent()),
              let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func clear() {
        guard let url = fileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
