import SwiftUI
import UIKit

/// 本体アプリの色と書体。アイコンの藍・浅葱を引き継ぎ、山吹は「今日・現在・オン」にだけ使う。
/// 見出しと原稿用紙は明朝（iOS に入っているヒラギノ明朝）、本文と操作は標準のゴシック。
enum Theme {
    static let background = dynamic(light: 0xE9EEF6, dark: 0x131A3E)
    static let ink = dynamic(light: 0x18204A, dark: 0xEEF3FA)
    static let subtext = dynamic(light: 0x55617F, dark: 0xA9B8CF)
    static let card = dynamic(light: 0xFFFFFF, 0.72, dark: 0xFFFFFF, 0.08)
    static let line = dynamic(light: 0x18204A, 0.11, dark: 0xFFFFFF, 0.12)
    /// 原稿用紙の罫
    static let grid = dynamic(light: 0x218296, 0.45, dark: 0x7FC4CF, 0.40)
    /// 文字の入ったマス
    static let filled = dynamic(light: 0x218296, 0.09, dark: 0x7FC4CF, 0.15)
    /// 山吹
    static let accent = dynamic(light: 0xE9A820, dark: 0xF5C257)
    static let onAccent = dynamic(light: 0x2B2100, dark: 0x2B2100)
    /// 浅葱。タブの選択・印
    static let tint = dynamic(light: 0x176B7D, dark: 0x8AD3DD)
    /// 棒グラフ・控えめなボタンの面
    static let muted = dynamic(light: 0x18204A, 0.13, dark: 0xFFFFFF, 0.17)
    static let danger = dynamic(light: 0xB8332A, dark: 0xFF9B92)
    /// 背景の波紋と、右上の光
    static let ripple = dynamic(light: 0x176B7D, 0.19, dark: 0x8AD3DD, 0.22)
    static let glow = dynamic(light: 0x9FD9DF, dark: 0x2A7F95)

    /// 明朝。Dynamic Type に合わせて大きさが変わる
    static func display(_ size: CGFloat, relativeTo style: Font.TextStyle = .title) -> Font {
        .custom("HiraMinProN-W6", size: size, relativeTo: style)
    }

    static func mincho(_ size: CGFloat) -> Font {
        .custom("HiraMinProN-W3", fixedSize: size)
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

// MARK: - 背景

/// 声の波紋。右上から同心円の輪が広がり、遠くへいくほど消える
struct RippleBackground: View {
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Theme.background
                RadialGradient(colors: [Theme.glow, Theme.glow.opacity(0)], center: .topTrailing,
                               startRadius: 0, endRadius: geometry.size.width * 0.8)
                Canvas { context, size in
                    let center = CGPoint(x: size.width, y: 0)
                    let farthest = hypot(size.width, size.height) * 0.9
                    var radius: CGFloat = 45
                    while radius < farthest {
                        let fade = max(0, 1 - radius / farthest)
                        let ring = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                          width: radius * 2, height: radius * 2))
                        context.stroke(ring, with: .color(Theme.ripple.opacity(Double(fade))), lineWidth: 1.4)
                        radius += 46
                    }
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

// MARK: - ヘッダー

/// リキッドグラスのヘッダー。スクロールした本文がこの下を通る
struct GlassHeader<Trailing: View, Accessory: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing
    /// ヘッダーの右に離して置く丸いボタン（検索など）
    @ViewBuilder var accessory: Accessory

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                HStack {
                    Text(title)
                        .font(Theme.display(21))
                        .foregroundStyle(Theme.ink)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    trailing
                }
                .padding(.leading, 20)
                .padding(.trailing, 8)
                .frame(minHeight: 52)
                .glassEffect(.regular, in: .capsule)
                accessory
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 10)
    }
}

extension GlassHeader where Accessory == EmptyView {
    init(title: String, @ViewBuilder trailing: () -> Trailing) {
        self.init(title: title, trailing: trailing, accessory: { EmptyView() })
    }
}

extension GlassHeader where Trailing == EmptyView, Accessory == EmptyView {
    init(title: String) {
        self.init(title: title, trailing: { EmptyView() }, accessory: { EmptyView() })
    }
}

/// ヘッダーの中の小さな札（「準備OK」「128件」など）
struct HeaderPill: View {
    let text: String
    var dot = false

    var body: some View {
        HStack(spacing: 6) {
            if dot {
                Circle().fill(Theme.accent).frame(width: 8, height: 8)
            }
            Text(text)
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 13)
        .padding(.vertical, 7)
        .background(Theme.card, in: .capsule)
    }
}

// MARK: - 画面の入れ物

/// ガラスのヘッダーと波紋の背景を持つ、縦にスクロールする画面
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
        .background { RippleBackground() }
        .toolbar(.hidden, for: .navigationBar)
    }
}

extension View {
    /// 半透明のカード
    func card(padding: CGFloat = 16) -> some View {
        self
            .padding(.horizontal, 18)
            .padding(.vertical, padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: .rect(cornerRadius: 24))
    }

    /// 別画面（APIキー・ログなど）の背景と見出しの色
    func themedSubpage(_ title: String) -> some View {
        self
            .scrollContentBackground(.hidden)
            .background { RippleBackground() }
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
            .font(Theme.display(16, relativeTo: .headline))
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
            .font(.footnote)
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
            .font(.subheadline.weight(.semibold))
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
