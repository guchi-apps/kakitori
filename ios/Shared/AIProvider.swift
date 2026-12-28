import Foundation

/// 整形・声で指示・固有名詞の判定に使う AI の提供元（#245）。本体アプリの「AI」で選び、キーボードも読む
enum AIProvider: String {
    /// Claude API（自分の API キー）
    case claude
    /// ChatGPT のプラン（Plus・Pro）の枠
    case chatGPT

    private static let key = "aiProvider"

    static var current: AIProvider {
        get { AppGroup.defaults?.string(forKey: key).flatMap(AIProvider.init) ?? .claude }
        set { AppGroup.defaults?.set(newValue.rawValue, forKey: key) }
    }

    var model: AIModel {
        switch self {
        case .claude: .polish
        case .chatGPT: .chatGPTPlan
        }
    }

    /// 使う準備ができていないことを表す短い文
    var missingLabel: String {
        switch self {
        case .claude: "キー未設定"
        case .chatGPT: "未ログイン"
        }
    }

    /// 使う準備ができていないときに、キーボードの帯に出す理由
    var missingNotice: String {
        switch self {
        case .claude: "APIキーが未設定のため"
        case .chatGPT: "ChatGPT にログインしていないため"
        }
    }
}

/// 選んだ提供元を使うのに要るもの
enum AIAccess {
    case claude(apiKey: String)
    /// トークンは送る直前に `ChatGPTAccount` から取る
    case chatGPT

    /// 選んだ提供元の準備ができていなければ nil。もう一方へは切り替えない（文の送り先が黙って変わるため）
    static var current: AIAccess? {
        switch AIProvider.current {
        case .claude: APIKeyStore.read().map { .claude(apiKey: $0) }
        case .chatGPT: ChatGPTAccount.isLoggedIn ? .chatGPT : nil
        }
    }
}
