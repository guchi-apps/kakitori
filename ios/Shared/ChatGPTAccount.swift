import Foundation
import Security

/// 「Sign in with ChatGPT」のログイン情報（#245）。オープンソース・ローカル動作のアプリ向けの手順
/// （https://developers.openai.com/siwc/token-sharing-open-source）に沿う。ログインの画面は本体アプリの `ChatGPTLogin`。
/// トークンは Keychain だけに置き、ログにもエラーにも含めない。
enum ChatGPTAccount {
    static let issuer = "https://auth.openai.com"
    static let resource = "https://api.openai.com/v1"
    static let planScope = "chatgpt.tokens.use.direct"
    /// 利用枠の残りを見る・アプリごとの上限を決めるページ
    static let usageURL = URL(string: "https://chatgpt.com/settings/usage")!

    private static let tokenURL = URL(string: "\(issuer)/api/accounts/oauth/token")!
    private static let revokeURL = URL(string: "\(issuer)/api/accounts/oauth/revoke")!

    struct Credential: Codable {
        /// この端末を表す番号。ログアウトしても使い続ける
        var hostID = "urn:uuid:\(UUID().uuidString.lowercased())"
        /// 初回のログインで発行された、このアプリの登録番号
        var clientID: String?
        /// ログインした人（ID トークンの `sub`）
        var subject: String?
        var idToken: String?
        var accessToken: String?
        /// 更新のたびに入れ替わる。もう使えないと分かったら nil
        var refreshToken: String?
        var expiresAt: Date?
        /// 更新した直後のトークンでも API が 401 を返した。ログアウトで取り消せるように、トークンは残す
        var isRejected: Bool?

        var isUsable: Bool { refreshToken != nil && isRejected != true }

        fileprivate var freshAccessToken: String? { token(validFor: 300) }

        fileprivate func token(validFor seconds: TimeInterval) -> String? {
            guard let expiresAt, expiresAt.timeIntervalSinceNow > seconds else { return nil }
            return accessToken
        }
    }

    struct Tokens: Decodable {
        let accessToken: String
        let refreshToken: String?
        let idToken: String?
        let expiresIn: Double
        let scope: String?
    }

    /// トークンの受け口が返したエラーの番号
    struct OAuthError: Error { let code: String }

    private static let item = KeychainItem(service: "chatgpt-account")

    static var credential: Credential? {
        item.read().flatMap { try? JSONDecoder().decode(Credential.self, from: $0) }
    }

    static var isLoggedIn: Bool { credential?.isUsable == true }

    /// ログインした記録がある。ログインが切れた後も、別のアカウントへ替えるにはログアウトが要る
    static var isRegistered: Bool { credential?.clientID != nil }

    static func save(_ credential: Credential) -> OSStatus {
        guard let data = try? JSONEncoder().encode(credential) else { return errSecParam }
        let status = item.save(data)
        if status != errSecSuccess { SharedLog.add("chatgpt", "ログイン情報を保存できません status=\(status)") }
        return status
    }

    // MARK: - トークンの更新

    /// 期限が近ければ更新して返す。`rejected`（API が 401 を返したトークン）は、期限内でも使わずに更新する
    static func accessToken(replacing rejected: String? = nil) async throws -> String {
        guard let credential, credential.isUsable else { throw TextPolisher.Failure.needsLogin }
        if let token = credential.freshAccessToken, token != rejected { return token }
        // 途中で取り消すと、入れ替わった後のトークンを受け取れずログインが切れる。呼び出し元の取り消しから切り離す
        return try await Task.detached { try await refresh(replacing: rejected) }.value
    }

    /// 更新した後のトークンでも 401 だったときに、ログインが切れた扱いにする
    static func reject(_ token: String) {
        // 札を取れないときは、もう一方が更新かログアウトをしている。上書きしないで次の機会に任せる
        let owner = UUID().uuidString
        guard RefreshLease.acquire(owner) else { return }
        defer { RefreshLease.release(owner) }
        guard var current = credential, current.accessToken == token else { return }
        current.isRejected = true
        _ = save(current)
    }

    /// 更新するとリフレッシュトークンも入れ替わるので、本体アプリとキーボードの中で1つだけが行う
    private static func refresh(replacing rejected: String?) async throws -> String {
        let activity = ExpiringActivity(reason: "ChatGPT のログインの更新")
        defer { activity.end() }

        let owner = UUID().uuidString
        let deadline = Date().addingTimeInterval(12)
        while !RefreshLease.acquire(owner) {
            try await Task.sleep(for: .milliseconds(200))
            if let token = credential?.freshAccessToken, token != rejected { return token }
            if Date() > deadline { throw TextPolisher.Failure.timeout }
        }
        defer { RefreshLease.release(owner) }

        // 待つ間に、もう一方が更新かログアウトを済ませていることがある
        guard var current = credential, let used = current.refreshToken, let clientID = current.clientID else {
            throw TextPolisher.Failure.needsLogin
        }
        if let token = current.freshAccessToken, token != rejected { return token }
        do {
            let tokens = try await requestTokens([
                "grant_type": "refresh_token", "client_id": clientID, "refresh_token": used,
            ])
            current.apply(tokens)
            guard credential?.refreshToken == used else { throw TextPolisher.Failure.needsLogin }
            _ = save(current)
            return tokens.accessToken
        } catch let error as OAuthError {
            SharedLog.add("chatgpt", "ログインの更新に失敗: \(error.code)")
            guard unusableCodes.contains(error.code) else {
                if let token = current.token(validFor: 30), token != rejected { return token }
                throw TextPolisher.Failure.badResponse
            }
            // 使えないと言われたのが今のトークンのときだけ、ログインが切れた扱いにする
            if credential?.refreshToken == used {
                current.accessToken = nil
                current.refreshToken = nil
                current.expiresAt = nil
                _ = save(current)
            }
            throw TextPolisher.Failure.needsLogin
        } catch let error as URLError {
            // 通信の失敗ではログイン情報を消さない。期限の前なら今のトークンで続ける
            if let token = current.token(validFor: 30), token != rejected { return token }
            throw TextPolisher.Failure(error)
        }
    }

    /// もう更新に使えないことを表す番号
    private static let unusableCodes: Set<String> = [
        "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
        "refresh_token_invalidated", "refresh_token_reused",
    ]

    // MARK: - ログアウト

    /// ログアウトする。OpenAI 側の取り消しまで確かめられたら true。確かめられなくても、この端末からは消す
    static func logOut() async -> Bool {
        let owner = UUID().uuidString
        let deadline = Date().addingTimeInterval(12)
        // 更新の途中で消すと、入れ替わった後のトークンが取り消されずに残る
        while !RefreshLease.acquire(owner), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(200))
        }
        defer { RefreshLease.release(owner) }
        guard let old = credential else { return true }
        var isRevoked = true
        if let token = old.refreshToken, let clientID = old.clientID {
            let answer = try? await post(revokeURL, [
                "token": token, "token_type_hint": "refresh_token", "client_id": clientID,
            ])
            isRevoked = answer?.status == 200
        }
        // 登録番号は最初にログインした人に結び付くので、別の人でも入れるように端末の番号だけを残す
        let status = save(Credential(hostID: old.hostID))
        if status != errSecSuccess { _ = item.delete() }
        return isRevoked
    }

    // MARK: - 通信

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 10
        return URLSession(configuration: configuration)
    }()

    static func requestTokens(_ fields: [String: String]) async throws -> Tokens {
        let (data, status) = try await post(tokenURL, fields.merging(["resource": resource]) { $1 })
        guard status == 200 else { throw OAuthError(code: errorCode(in: data) ?? "http \(status)") }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let tokens = try? decoder.decode(Tokens.self, from: data) else { throw OAuthError(code: "bad response") }
        return tokens
    }

    private static func post(_ url: URL, _ fields: [String: String]) async throws -> (data: Data, status: Int) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "content-type")
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        request.httpBody = Data(fields.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }.joined(separator: "&").utf8)
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// `{"error":"番号"}` か `{"error":{"code":"番号"}}` の番号。説明文は読まない
    static func errorCode(in data: Data) -> String? {
        let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return body?["error"] as? String ?? (body?["error"] as? [String: Any])?["code"] as? String
    }
}

extension ChatGPTAccount.Credential {
    mutating func apply(_ tokens: ChatGPTAccount.Tokens) {
        accessToken = tokens.accessToken
        refreshToken = tokens.refreshToken ?? refreshToken
        idToken = tokens.idToken ?? idToken
        expiresAt = Date().addingTimeInterval(tokens.expiresIn)
        isRejected = nil
    }
}

/// 更新してよいのは1つだけ、という札。Keychain に同じ項目は1つしか足せないことを、プロセスをまたぐ排他に使う。
/// App Group のファイルのロックは、持ったまま休止すると iOS に終了させられるので使わない
private enum RefreshLease {
    /// 持ったまま落ちたときに、ほかが取り直せるまでの時間（秒）。通信の上限（10秒）より長くする
    private static let lifetime: TimeInterval = 30
    private static let query = KeychainItem(service: "chatgpt-refresh-lease").query

    static func acquire(_ owner: String) -> Bool {
        if add(owner) { return true }
        var reading = query
        reading[kSecReturnData as String] = true
        reading[kSecReturnAttributes as String] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(reading as CFDictionary, &found) == errSecSuccess,
              let item = found as? [String: Any], let holder = item[kSecAttrLabel as String] as? String else {
            return false
        }
        let takenAt = (item[kSecValueData as String] as? Data)
            .flatMap { String(data: $0, encoding: .utf8) }.flatMap(TimeInterval.init) ?? 0
        guard abs(Date().timeIntervalSince1970 - takenAt) > lifetime else { return false }
        // 古い札だけを名指しで消す。同時に取り直した別のプロセスの新しい札は消さない
        release(holder)
        return add(owner)
    }

    static func release(_ owner: String) {
        SecItemDelete(query.merging([kSecAttrLabel as String: owner]) { $1 } as CFDictionary)
    }

    private static func add(_ owner: String) -> Bool {
        SecItemAdd(query.merging([
            kSecAttrLabel as String: owner,
            kSecValueData as String: Data("\(Date().timeIntervalSince1970)".utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]) { $1 } as CFDictionary, nil) == errSecSuccess
    }
}

/// 短い処理の途中で画面が外れても、終わるまで休止を待ってもらう。拡張でも使える
private final class ExpiringActivity: @unchecked Sendable {
    private let finished = DispatchSemaphore(value: 0)

    init(reason: String) {
        ProcessInfo.processInfo.performExpiringActivity(withReason: reason) { [finished] isExpired in
            if isExpired { finished.signal() } else { finished.wait() }
        }
    }

    func end() { finished.signal() }
}
