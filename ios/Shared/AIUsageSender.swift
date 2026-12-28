import Foundation
import Security

/// AI の使用量（`AIUsage`）を AIDE へ送り、ステータスハブに出せるようにする（#210）。
/// 送るのは日付・モデル名・回数・トークン数だけ。送信用のトークンを保存するまでは何も送らない。
/// 各日の累計を送り、AIDE は同じ日付・モデルを上書きするので、送り直しても二重に数えない。
/// AIDE は端末を区別しないので、送る端末は1台が前提
enum AIUsageSender {
    private static let url = URL(string: "https://aide.gucchii.com/api/ai-usage/kakitori")!
    /// このトークンでできるのは使用量の書き込みだけ
    private static let token = KeychainItem(service: "aide-kakitori-usage-token")
    private static let sentAtKey = "aiUsageSentAt"
    private static let sentBodyKey = "aiUsageSentBody"
    private static let errorKey = "aiUsageSendError"
    private static let rejectedKey = "aiUsageSendRejected"
    /// 話しながら直す間は記録が続くので、この間の分はまとめて送る
    private static let delay = Duration.seconds(5)
    private static let lock = NSLock()
    private static var isScheduled = false

    struct Status {
        var sentAt: Date?
        /// 直前の送信が失敗した理由
        var error: String?
    }

    static var status: Status {
        Status(sentAt: AppGroup.defaults?.object(forKey: sentAtKey) as? Date,
               error: AppGroup.defaults?.string(forKey: errorKey))
    }

    static var hasToken: Bool { token.read() != nil }

    static func saveToken(_ value: String) -> OSStatus {
        let result = token.save(Data(value.utf8))
        if result == errSecSuccess { reset() }
        return result
    }

    static func deleteToken() -> OSStatus {
        let result = token.delete()
        if result == errSecSuccess { reset() }
        return result
    }

    private static func reset() {
        for key in [sentAtKey, sentBodyKey, errorKey, rejectedKey] {
            AppGroup.defaults?.removeObject(forKey: key)
        }
    }

    /// 使用量を記録した後に呼ぶ。少し待ってから、その時点の累計を送る。
    /// キーボードが止められて送れなくても、次の記録か本体アプリを開いたときに届く
    static func schedule() {
        lock.lock()
        defer { lock.unlock() }
        guard !isScheduled else { return }
        isScheduled = true
        Task {
            try? await Task.sleep(for: delay)
            lock.withLock { isScheduled = false }
            await send()
        }
    }

    /// - Parameter force: 「今すぐ送る」。前に送った内容と同じでも、トークンが断られた後でも送る
    static func send(force: Bool = false) async {
        guard let data = token.read(), let value = String(data: data, encoding: .utf8) else { return }
        // 断られたトークンで送り続けると、AIDE が一時的に締め出す
        if !force, AppGroup.defaults?.bool(forKey: rejectedKey) == true { return }
        guard let body = body(of: AIUsage.records) else { return }
        if !force, body == AppGroup.defaults?.data(forKey: sentBodyKey) { return }

        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("Bearer \(value)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch code {
            case 200:
                AppGroup.defaults?.set(Date(), forKey: sentAtKey)
                AppGroup.defaults?.set(body, forKey: sentBodyKey)
                AppGroup.defaults?.removeObject(forKey: errorKey)
                AppGroup.defaults?.removeObject(forKey: rejectedKey)
            case 401:
                AppGroup.defaults?.set(true, forKey: rejectedKey)
                fail("トークンが違います。貼り直してください")
            default:
                fail("送れませんでした（status=\(code)）")
            }
        } catch {
            fail("通信できませんでした")
        }
    }

    private static func fail(_ message: String) {
        AppGroup.defaults?.set(message, forKey: errorKey)
        SharedLog.add("usage", "使用量の送信に失敗: \(message)")
    }

    private struct Record: Encodable {
        let date: String
        let model: String
        let calls: Int
        let inputTokens: Int
        let outputTokens: Int
    }

    /// 同じ記録からは同じバイト列になるように並べる
    private static func body(of records: [String: [String: AITokens]]) -> Data? {
        let list = records.keys.sorted().flatMap { day in
            (records[day] ?? [:]).sorted { $0.key < $1.key }.map { model, used in
                Record(date: gregorian(day), model: model, calls: used.count,
                       inputTokens: used.input, outputTokens: used.output)
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(["records": list])
    }

    /// 記録の日付は端末の暦（和暦などもある）なので、AIDE が受け付ける西暦に直す
    private static func gregorian(_ day: String) -> String {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        let current = Calendar.current
        guard current.identifier != .gregorian, parts.count == 3,
              let date = current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
        else { return day }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = current.timeZone
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }
}
