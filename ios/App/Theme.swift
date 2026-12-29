import SwiftUI
import UIKit

/// 本体アプリの色と書体。無地の白・黒に山吹を 1 色。山吹は「今日・現在・オン」とアイコンに使う。
/// 文字は同梱の LINE Seed JP（`App/Fonts/`。SIL OFL）。キーボードは iOS 標準の書体のまま。
enum Theme {
    static let background = dynamic(light: 0xF6F5F2, dark: 0x0F0E0C)
    static let ink = dynamic(light: 0x17140C, dark: 0xF6F3EA)
    static let subtext = dynamic(light: 0x6E6A60, dark: 0xA29D90)
    static let card = dynamic(light: 0xFFFFFF, dark: 0x1C1A16)
    static let line = dynamic(light: 0xE7E4DC, dark: 0x302D26)
    /// 原稿用紙の罫
    static let grid = dynamic(light: 0xE7E4DC, dark: 0x343027)
    /// 文字の入ったマス
    static let filled = dynamic(light: 0xFFF3D1, dark: 0x3A2F10)
    /// 山吹
    static let accent = dynamic(light: 0xFFC22E, dark: 0xFFC22E)
    static let onAccent = dynamic(light: 0x17140C, dark: 0x17140C)
    /// 文字に使う山吹（地の上で読める濃さ）。タブの選択・リンク
    static let tint = dynamic(light: 0x8A5F00, dark: 0xFFCF5C)
    /// 棒グラフ・控えめなボタンの面
    static let muted = dynamic(light: 0xE7E4DC, dark: 0x302D26)
    static let danger = dynamic(light: 0xB8332A, dark: 0xFF9B92)
    /// ChatGPT の青緑。「AI」の画面で Claude（山吹）と分けるためだけに使う
    static let chatGPT = dynamic(light: 0x1F7F73, dark: 0x3DB3A3)
    static let onChatGPT = dynamic(light: 0xFFFFFF, dark: 0x17140C)
    static let chatGPTText = dynamic(light: 0x1F6F65, dark: 0x6FD0C2)
    static let chatGPTFilled = dynamic(light: 0xE3F4F1, dark: 0x14302C)

    /// カードの角の丸み
    static let radius: CGFloat = 22

    enum Weight: String {
        case regular = "LINESeedJP-Regular"
        case bold = "LINESeedJP-Bold"
        case heavy = "LINESeedJP-ExtraBold"
    }

    /// iOS 標準の文字の大きさに合わせた LINE Seed JP。Dynamic Type に追従する
    static func font(_ style: Font.TextStyle, _ weight: Weight = .regular) -> Font {
        font(size(of: style), weight, relativeTo: style)
    }

    static func font(_ size: CGFloat, _ weight: Weight, relativeTo style: Font.TextStyle) -> Font {
        .custom(weight.rawValue, size: size, relativeTo: style)
    }

    /// 原稿用紙のマスの中。マスに合わせるので大きさを変えない
    static func cell(_ size: CGFloat) -> Font {
        .custom(Weight.regular.rawValue, fixedSize: size)
    }

    private static func size(of style: Font.TextStyle) -> CGFloat {
        switch style {
        case .largeTitle: 34
        case .title: 28
        case .title2: 22
        case .title3: 20
        case .headline, .body: 17
        case .callout: 16
        case .subheadline: 15
        case .footnote: 13
        case .caption: 12
        case .caption2: 11
        default: 17
        }
    }

    /// ナビゲーションバー・タブバーは UIKit が描くので、書体を別に指定する
    static func applyBarFonts() {
        func scaled(_ weight: Weight, _ size: CGFloat) -> UIFont {
            let font = UIFont(name: weight.rawValue, size: size) ?? .systemFont(ofSize: size)
            return UIFontMetrics.default.scaledFont(for: font, maximumPointSize: size * 1.3)
        }
        UINavigationBar.appearance().titleTextAttributes = [.font: scaled(.bold, 17)]
        for state: UIControl.State in [.normal, .highlighted, .disabled] {
            UIBarButtonItem.appearance().setTitleTextAttributes([.font: scaled(.bold, 16)], for: state)
        }
        for state: UIControl.State in [.normal, .selected] {
            UITabBarItem.appearance().setTitleTextAttributes([.font: scaled(.bold, 10)], for: state)
        }
    }

    private static func dynamic(light: UInt32, _ lightAlpha: CGFloat = 1,
                                dark: UInt32, _ darkAlpha: CGFloat = 1) -> Color {
        Color(UIColor { trait in
            trait.userInterfaceStyle == .dark ? UIColor(hex: dark, alpha: darkAlpha) : UIColor(hex: light, alpha: lightAlpha)
        })
    }
}

private extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

/// 「AI」の画面での提供元の色
extension AIProvider {
    /// 面・棒・印
    var color: Color { self == .claude ? Theme.accent : Theme.chatGPT }
    /// `color` の上の文字
    var onColor: Color { self == .claude ? Theme.onAccent : Theme.onChatGPT }
    /// 地の上で読める濃さの文字
    var textColor: Color { self == .claude ? Theme.tint : Theme.chatGPTText }
    /// 選んでいるカードの面
    var filled: Color { self == .claude ? Theme.filled : Theme.chatGPTFilled }
}

// MARK: - ヘッダー

/// 画面の上の見出し。スクロールした本文がこの下を通るので、地の色で塗る
struct ScreenHeader<Trailing: View, Accessory: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing
    /// ヘッダーの右に離して置く丸いボタン（検索など）
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(Theme.font(22, .heavy, relativeTo: .title2))
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing
            accessory
        }
        .frame(minHeight: 52)
        .padding(.leading, 22)
        .padding(.trailing, 18)
        .padding(.top, 4)
        .padding(.bottom, 6)
        .background(Theme.background)
    }
}

extension ScreenHeader where Accessory == EmptyView {
    init(title: String, @ViewBuilder trailing: () -> Trailing) {
        self.init(title: title, trailing: trailing, accessory: { EmptyView() })
    }
}

extension ScreenHeader where Trailing == EmptyView, Accessory == EmptyView {
    init(title: String) {
        self.init(title: title, trailing: { EmptyView() }, accessory: { EmptyView() })
    }
}

/// ヘッダーの中の小さな札（「準備OK」「128件」など）
struct HeaderPill: View {
    let text: String
    var dot = false
    var dotColor = Theme.accent

    var body: some View {
        HStack(spacing: 6) {
            if dot {
                Circle().fill(dotColor).frame(width: 8, height: 8)
            }
            Text(text)
        }
        .font(Theme.font(.footnote, .bold))
        .foregroundStyle(Theme.subtext)
    }
}

// MARK: - 画面の入れ物

/// 見出しと無地の背景を持つ、縦にスクロールする画面
struct ThemedScreen<Header: View, Content: View>: View {
    @ViewBuilder var header: Header
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                content
            }
            .padding(.horizontal, 18)
            .padding(.top, 4)
            .padding(.bottom, 28)
        }
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .background { Theme.background.ignoresSafeArea() }
        .toolbar(.hidden, for: .navigationBar)
    }
}

extension View {
    /// カード
    func card(padding: CGFloat = 16) -> some View {
        self
            .padding(.horizontal, 18)
            .padding(.vertical, padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: .rect(cornerRadius: Theme.radius))
    }

    /// 別画面（APIキー・ログなど）の背景と見出しの色
    func themedSubpage(_ title: String) -> some View {
        self
            .scrollContentBackground(.hidden)
            .background { Theme.background.ignoresSafeArea() }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// カードの上に置く節の見出し
struct SectionTitle: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(Theme.font(16, .bold, relativeTo: .headline))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 6)
            .padding(.top, 8)
            .accessibilityAddTraits(.isHeader)
    }
}

/// カードの下に置く補足
struct SectionNote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(Theme.font(.footnote))
            .foregroundStyle(Theme.subtext)
            .padding(.horizontal, 8)
            .padding(.top, -4)
    }
}

/// カードの中の 1 行。2 行目からは上に区切り線を引く
struct CardRow<Trailing: View>: View {
    let title: String
    var divider = true
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(spacing: 0) {
            if divider { Theme.line.frame(height: 1) }
            HStack {
                Text(title).foregroundStyle(Theme.ink)
                Spacer(minLength: 12)
                trailing
                    .foregroundStyle(Theme.subtext)
                    .multilineTextAlignment(.trailing)
            }
            .frame(minHeight: 48)
        }
    }
}

/// 山吹の小さなボタン（「設定を開く」など）
struct AccentButtonStyle: ButtonStyle {
    var prominent = true
    var textColor: Color?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.font(.subheadline, .bold))
            .foregroundStyle(textColor ?? (prominent ? Theme.onAccent : Theme.ink))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(prominent ? Theme.accent : Theme.muted, in: .capsule)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

enum DateText {
    private static let locale = Locale(identifier: "ja_JP")

    /// 12月21日 月曜日
    static func day(_ date: Date) -> String { format(date, "M月d日 EEEE") }

    /// 12月
    static func month(_ date: Date) -> String { format(date, "M月") }

    /// 9:38
    static func time(_ date: Date) -> String { format(date, "H:mm") }

    /// 月
    static func weekday(_ date: Date) -> String { format(date, "E") }

    /// 今日・昨日・12月19日 土曜日
    static func relativeDay(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "今日" }
        if calendar.isDateInYesterday(date) { return "昨日" }
        return day(date)
    }

    private static func format(_ date: Date, _ template: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateFormat = template
        return formatter.string(from: date)
    }
}
