import AuthenticationServices
import CryptoKit
import Network
import UIKit

/// 「Sign in with ChatGPT」のログイン画面（#245）。
/// 戻り先は `http://127.0.0.1` と決まっているので、ログインの間だけアプリの中で待ち受け、
/// 受けた結果を `kakitori://` へ転送して `ASWebAuthenticationSession` に渡す。
/// iOS のアプリから使う方法は公式の資料に無いが、この受け方は実機で動いた（0.16.0。#273）
@MainActor
final class ChatGPTLogin: NSObject, ASWebAuthenticationPresentationContextProviding {
    enum Failure: Error {
        case cancelled
        case denied
        case planNotGranted
        case differentAccount
        case listener
        case keychain
        case other(String)

        var message: String? {
            switch self {
            case .cancelled: nil
            case .denied: "ChatGPT の画面で許可されませんでした"
            case .planNotGranted: "ChatGPT のプランの利用が許可されていません。Plus か Pro のアカウントで許可してください"
            case .differentAccount: "前と違うアカウントです。一度ログアウトしてから、ログインしてください"
            case .listener: "ログインの結果を受け取る準備ができませんでした。少し待ってやり直してください"
            case .keychain: "ログイン情報を保存できませんでした"
            case .other(let reason): "ログインできませんでした（\(reason)）"
            }
        }
    }

    private static let scheme = "kakitori"
    private var session: ASWebAuthenticationSession?

    func run() async throws {
        var credential = ChatGPTAccount.credential ?? ChatGPTAccount.Credential()
        let state = Self.random(), nonce = Self.random(), verifier = Self.random()

        let receiver = LoopbackReceiver(forwardingTo: "\(Self.scheme)://chatgpt-login")
        do { try await receiver.start() } catch { throw Failure.listener }
        defer { receiver.stop() }
        // 確認コードを見に別のアプリへ移ると、待ち受けが切れることがある。戻ったら作り直す
        let observer = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { _ in Task { try? await receiver.start() } }
        defer { NotificationCenter.default.removeObserver(observer) }

        let callback = try await open(authorizeURL(credential, state: state, nonce: nonce, verifier: verifier))
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == state else { throw Failure.other("state") }
        if let error = value("error") { throw error == "access_denied" ? Failure.denied : Failure.other(error) }
        guard let code = value("code") else { throw Failure.other("code") }
        let issued = value("client_id")
        if let saved = credential.clientID, let issued, issued != saved { throw Failure.differentAccount }
        guard let clientID = credential.clientID ?? issued else { throw Failure.other("client_id") }

        let tokens: ChatGPTAccount.Tokens
        do {
            tokens = try await ChatGPTAccount.requestTokens([
                "grant_type": "authorization_code", "client_id": clientID, "code": code,
                "code_verifier": verifier, "redirect_uri": LoopbackReceiver.redirectURI,
            ])
        } catch let error as ChatGPTAccount.OAuthError {
            throw Failure.other(error.code)
        } catch {
            throw Failure.other("通信エラー")
        }
        let subject = try Self.subject(of: tokens.idToken, clientID: clientID, nonce: nonce)
        if let saved = credential.subject, saved != subject { throw Failure.differentAccount }
        guard tokens.scope?.split(separator: " ").contains(Substring(ChatGPTAccount.planScope)) == true else {
            throw Failure.planNotGranted
        }
        guard tokens.refreshToken != nil else { throw Failure.other("refresh_token") }
        credential.clientID = clientID
        credential.subject = subject
        credential.apply(tokens)
        guard ChatGPTAccount.save(credential) == errSecSuccess else { throw Failure.keychain }
        SharedLog.add("chatgpt", "ログインしました")
    }

    private func authorizeURL(_ credential: ChatGPTAccount.Credential, state: String, nonce: String,
                              verifier: String) -> URL {
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        var query = [
            "response_type": "code", "redirect_uri": LoopbackReceiver.redirectURI,
            "scope": "openid profile email offline_access resource.invoke \(ChatGPTAccount.planScope)",
            "resource": ChatGPTAccount.resource, "state": state, "nonce": nonce,
            "code_challenge": challenge, "code_challenge_method": "S256", "ext_agent_host_id": credential.hostID,
        ]
        if let clientID = credential.clientID {
            query["client_id"] = clientID
            query["id_token_hint"] = credential.idToken
        } else {
            query["client_id"] = "dynamic_agent_client"
            query["agent_name_hint"] = "kakitori"
        }
        var components = URLComponents(string: "\(ChatGPTAccount.issuer)/api/accounts/authorize")!
        components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        return components.url!
    }

    private func open(_ url: URL) async throws -> URL {
        defer { session = nil }
        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callback: .customScheme(Self.scheme)) { url, error in
                if let url { return continuation.resume(returning: url) }
                let code = (error as? ASWebAuthenticationSessionError)?.code
                continuation.resume(throwing: code == .canceledLogin ? Failure.cancelled : Failure.other("ログイン画面"))
            }
            session.presentationContextProvider = self
            self.session = session
            // 始められないときも、上の完了処理が呼ばれる
            session.start()
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.compactMap(\.keyWindow).first ?? ASPresentationAnchor()
    }

    /// ID トークンの中身を確かめて `sub` を返す。
    /// トークンの受け口から TLS で直接受け取ったものだけを読むので、署名は確かめない（OpenID Connect Core 3.1.3.7）
    private static func subject(of idToken: String?, clientID: String, nonce: String) throws -> String {
        let parts = idToken?.split(separator: ".") ?? []
        guard parts.count == 3 else { throw Failure.other("id_token") }
        var body = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        body += String(repeating: "=", count: (4 - body.count % 4) % 4)
        guard let data = Data(base64Encoded: body),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let subject = claims["sub"] as? String, let expiry = claims["exp"] as? Double else {
            throw Failure.other("id_token")
        }
        let audience = claims["aud"] as? [String] ?? (claims["aud"] as? String).map { [$0] } ?? []
        guard claims["iss"] as? String == ChatGPTAccount.issuer, audience.contains(clientID),
              claims["nonce"] as? String == nonce, expiry > Date().timeIntervalSince1970 - 60 else {
            throw Failure.other("id_token")
        }
        return subject
    }

    private static func random() -> String {
        base64URL(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// この端末の中だけの待ち受け。`/auth/callback` に来た要求を、付いてきた値ごと別の URL へ転送する。中身はログに残さない
private final class LoopbackReceiver: @unchecked Sendable {
    private static let port: UInt16 = 53682
    private static let path = "/auth/callback"
    static let redirectURI = "http://127.0.0.1:\(port)\(path)"

    private let destination: String
    private let queue = DispatchQueue(label: "chatgpt-login")
    /// queue の上だけで触る
    private var listener: NWListener?
    private var isStopped = false

    init(forwardingTo destination: String) { self.destination = destination }

    /// 待ち受けを始める。動いていれば作り直す。
    /// 前の待ち受けがポートを手放すまで少しかかり、その間は「使用中」で失敗するので、間を置いて試し直す
    func start() async throws {
        for _ in 0..<10 {
            if (try? await listen()) != nil { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        try await listen()
    }

    private func listen() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard !isStopped else { return continuation.resume() }
                listener?.cancel()
                do {
                    let parameters = NWParameters.tcp
                    parameters.allowLocalEndpointReuse = true
                    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .init(rawValue: Self.port)!)
                    let new = try NWListener(using: parameters)
                    var waiting: CheckedContinuation<Void, Error>? = continuation
                    new.stateUpdateHandler = { state in
                        switch state {
                        case .ready:
                            waiting?.resume()
                            waiting = nil
                        case .failed(let error), .waiting(let error):
                            SharedLog.add("chatgpt", "ログインの待ち受けに失敗: \(error)")
                            waiting?.resume(throwing: error)
                            waiting = nil
                        case .cancelled:
                            waiting?.resume(throwing: CancellationError())
                            waiting = nil
                        default: break
                        }
                    }
                    new.newConnectionHandler = { [weak self] connection in
                        guard let self else { return connection.cancel() }
                        connection.start(queue: self.queue)
                        self.receive(connection, Data())
                    }
                    listener = new
                    new.start(queue: queue)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func stop() {
        queue.async { [self] in
            isStopped = true
            listener?.cancel()
            listener = nil
        }
    }

    private func receive(_ connection: NWConnection, _ received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else { return connection.cancel() }
            let all = received + (data ?? Data())
            if all.range(of: Data("\r\n\r\n".utf8)) != nil { return self.answer(connection, all) }
            guard error == nil, !isComplete, all.count < 65_536 else { return connection.cancel() }
            self.receive(connection, all)
        }
    }

    private func answer(_ connection: NWConnection, _ request: Data) {
        // 1行目は「GET /auth/callback?… HTTP/1.1」。空白と改行で区切るので、転送先に改行は混じらない
        let words = String(decoding: request, as: UTF8.self).split(maxSplits: 2, whereSeparator: \.isWhitespace)
        let prefix = "\(Self.path)?"
        let head: String
        if words.count == 3, words[0] == "GET", words[1].hasPrefix(prefix) {
            head = "HTTP/1.1 302 Found\r\nLocation: \(destination)?\(words[1].dropFirst(prefix.count))\r\n"
        } else {
            head = "HTTP/1.1 404 Not Found\r\n"
        }
        let response = Data("\(head)Cache-Control: no-store\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
        connection.send(content: response, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
    }
}
