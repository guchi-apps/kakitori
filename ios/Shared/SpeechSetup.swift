import Speech

/// 本体アプリ（モデルの用意）とキーボード（文字起こし）で同じ設定を使うための共通部分。
/// 認識は端末内だけで動く SpeechTranscriber を使う。サーバーで認識する方式は使わない。
enum SpeechSetup {
    static let locale = Locale(identifier: "ja-JP")

    /// この端末の SpeechTranscriber が日本語に対応していれば、そのロケールを返す
    static func supportedLocale() async -> Locale? {
        await SpeechTranscriber.supportedLocale(equivalentTo: locale)
    }

    static func makeTranscriber(locale: Locale) -> SpeechTranscriber {
        // volatileResults: 確定前の途中結果も返す。
        // fastResults: 途中結果を小刻みに早く返す（指定しないと、まとまって出る。その分、精度は下がりうる）
        SpeechTranscriber(locale: locale, transcriptionOptions: [],
                          reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
    }

    /// 認識モデルが端末にあるか。ダウンロードは始めない
    static func isInstalled(_ locale: Locale) async -> Bool {
        // アプリとキーボード拡張は別々にロケールを予約する必要がある。予約だけではダウンロードされない
        _ = try? await AssetInventory.reserve(locale: locale)
        let id = locale.identifier(.bcp47)
        return await SpeechTranscriber.installedLocales.contains { $0.identifier(.bcp47) == id }
    }
}
