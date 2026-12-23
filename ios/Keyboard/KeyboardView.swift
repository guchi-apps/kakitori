import UIKit

/// キーボードの面。最後に使った面を覚えて、次に開いたときに出す
enum KeyboardFace: String {
    case voice, kana, alphabet, number, symbol
}

/// 声以外の面のキーが押されたときに `KeyboardViewController` へ伝える操作
enum KeyAction {
    /// かなのキー
    case kana(String)
    /// そのまま入力する文字
    case text(String)
    /// 削除キーを押した・離した（または滑らせ始めた）。
    /// 離した位置で続けて、`deleteTap`（1 文字）か `deleteLine`（左へ滑らせた）を送る
    case deleteDown, deleteUp, deleteTap, deleteLine
    case space, enter
    /// ◀▶ を押した・離した
    case cursorDown(Int), cursorUp
    /// 小書き・濁点・半濁点の切り替え
    case modify
    case switchFace(KeyboardFace)
}

/// 声の面。上から、文字起こしの帯（認識結果に戻す・取り消し付き）・話すボタン・基本キー。
/// 状態は持たず、`KeyboardViewController` が `showBand` と `showMic` で反映する。
final class KeyboardView: UIView {
    enum BandStyle {
        case hint, cue, transcript, settled
    }

    enum MicStyle {
        case idle, busy, recording
    }

    static let height: CGFloat = 260

    let micButton = UIButton(configuration: .filled())
    let undoButton = UIButton(configuration: .gray())
    let restoreButton = UIButton(configuration: .gray())
    let globeButton = KeyboardView.makeKey(color: KeyboardView.keyColor)
    let spaceButton = KeyboardView.makeKey(color: KeyboardView.keyColor)
    let deleteButton = DeleteKey()
    let returnButton = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)
    let kanaButton = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)
    let alphabetButton = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)

    private let bandLabel = UILabel()
    private let innerRing = KeyboardView.makeRing(alpha: 0.35, cornerRadius: 43)
    private let outerRing = KeyboardView.makeRing(alpha: 0.15, cornerRadius: 51)

    static let keyColor = dynamic(light: .white, dark: UIColor(white: 0.42, alpha: 1))
    static let functionKeyColor = dynamic(
        light: UIColor(red: 0.67, green: 0.69, blue: 0.74, alpha: 1), dark: UIColor(white: 0.28, alpha: 1))
    private static let bandColor = dynamic(light: .white, dark: UIColor(white: 0.11, alpha: 1))

    override init(frame: CGRect) {
        super.init(frame: frame)
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    // MARK: - 反映

    func showBand(_ text: String, style: BandStyle) {
        bandLabel.text = text
        switch style {
        case .hint:
            bandLabel.font = .systemFont(ofSize: 13)
            bandLabel.textColor = .secondaryLabel
        case .cue:
            bandLabel.font = .systemFont(ofSize: 15)
            bandLabel.textColor = .secondaryLabel
        case .transcript:
            bandLabel.font = .systemFont(ofSize: 15)
            bandLabel.textColor = .label
        case .settled:
            bandLabel.font = .systemFont(ofSize: 15)
            bandLabel.textColor = .secondaryLabel
        }
    }

    func showMic(_ title: String, symbol: String?, style: MicStyle) {
        var configuration = UIButton.Configuration.filled()
        configuration.cornerStyle = .capsule
        configuration.title = title
        configuration.image = symbol.flatMap { UIImage(systemName: $0) }
        configuration.imagePadding = 8
        configuration.showsActivityIndicator = style == .busy
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = .boldSystemFont(ofSize: 20)
            return attributes
        }
        switch style {
        case .idle:
            configuration.baseBackgroundColor = .label
            configuration.baseForegroundColor = .systemBackground
        case .busy:
            configuration.baseBackgroundColor = Self.functionKeyColor
            configuration.baseForegroundColor = .label
        case .recording:
            configuration.baseBackgroundColor = .systemGray
            configuration.baseForegroundColor = .white
        }
        micButton.configuration = configuration
        micButton.accessibilityLabel = title
        if style != .recording { setLevel(0) }
        innerRing.isHidden = style != .recording
        outerRing.isHidden = style != .recording
    }

    /// マイクに入っている音の大きさ（0...1）に合わせて、ボタン周りの波紋を広げる
    func setLevel(_ level: CGFloat) {
        let level = min(max(level, 0), 1)
        UIView.animate(withDuration: 0.1, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.innerRing.transform = CGAffineTransform(scaleX: 1 + level * 0.06, y: 1 + level * 0.18)
            self.outerRing.transform = CGAffineTransform(scaleX: 1 + level * 0.12, y: 1 + level * 0.36)
        }
    }

    // MARK: - 組み立て

    private func build() {
        // 帯: 長い文は上の行を切り落として、末尾（いま話しているところ）を見せる
        let textArea = UIView()
        textArea.clipsToBounds = true
        bandLabel.numberOfLines = 0
        bandLabel.translatesAutoresizingMaskIntoConstraints = false
        textArea.addSubview(bandLabel)
        let centerY = bandLabel.centerYAnchor.constraint(equalTo: textArea.centerYAnchor)
        centerY.priority = .defaultLow
        NSLayoutConstraint.activate([
            bandLabel.leadingAnchor.constraint(equalTo: textArea.leadingAnchor),
            bandLabel.trailingAnchor.constraint(equalTo: textArea.trailingAnchor),
            bandLabel.bottomAnchor.constraint(lessThanOrEqualTo: textArea.bottomAnchor),
            centerY,
            textArea.heightAnchor.constraint(equalToConstant: ceil(UIFont.systemFont(ofSize: 15).lineHeight * 2)),
        ])

        var undo = Self.bandButtonConfiguration(title: "取り消し")
        undo.image = UIImage(systemName: "arrow.uturn.backward")
        undo.imagePadding = 4
        undo.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 12)
        undoButton.configuration = undo
        restoreButton.configuration = Self.bandButtonConfiguration(title: "認識結果に戻す")
        restoreButton.isHidden = true
        for button in [restoreButton, undoButton] {
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }

        let bandRow = UIStackView(arrangedSubviews: [textArea, restoreButton, undoButton])
        bandRow.spacing = 6
        bandRow.alignment = .center
        bandRow.isLayoutMarginsRelativeArrangement = true
        bandRow.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 8)
        let band = UIView()
        band.backgroundColor = Self.bandColor
        band.layer.cornerRadius = 10
        pin(bandRow, to: band)

        let micArea = UIView()
        for view in [outerRing, innerRing, micButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            micArea.addSubview(view)
        }
        NSLayoutConstraint.activate([
            micButton.centerXAnchor.constraint(equalTo: micArea.centerXAnchor),
            micButton.centerYAnchor.constraint(equalTo: micArea.centerYAnchor),
            micButton.widthAnchor.constraint(equalToConstant: 220),
            micButton.heightAnchor.constraint(equalToConstant: 72),
        ])
        for (ring, inset) in [(innerRing, CGFloat(7)), (outerRing, CGFloat(15))] {
            NSLayoutConstraint.activate([
                ring.topAnchor.constraint(equalTo: micButton.topAnchor, constant: -inset),
                ring.bottomAnchor.constraint(equalTo: micButton.bottomAnchor, constant: inset),
                ring.leadingAnchor.constraint(equalTo: micButton.leadingAnchor, constant: -inset),
                ring.trailingAnchor.constraint(equalTo: micButton.trailingAnchor, constant: inset),
            ])
        }

        globeButton.setImage(UIImage(systemName: "globe"), for: .normal)
        globeButton.accessibilityLabel = "次のキーボード"
        spaceButton.setTitle("空白", for: .normal)
        returnButton.setTitle("改行", for: .normal)
        kanaButton.setTitle("かな", for: .normal)
        alphabetButton.setTitle("ABC", for: .normal)
        let keyRow = UIStackView(arrangedSubviews: [
            globeButton, kanaButton, alphabetButton, spaceButton, deleteButton, returnButton,
        ])
        keyRow.spacing = 6
        NSLayoutConstraint.activate([
            globeButton.widthAnchor.constraint(equalToConstant: 40),
            kanaButton.widthAnchor.constraint(equalToConstant: 52),
            alphabetButton.widthAnchor.constraint(equalToConstant: 52),
            deleteButton.widthAnchor.constraint(equalToConstant: 52),
            returnButton.widthAnchor.constraint(equalToConstant: 72),
        ])

        let stack = UIStackView(arrangedSubviews: [band, micArea, keyRow])
        stack.axis = .vertical
        NSLayoutConstraint.activate([
            band.heightAnchor.constraint(equalToConstant: 60),
            keyRow.heightAnchor.constraint(equalToConstant: 44),
        ])
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
    }

    private func pin(_ view: UIView, to container: UIView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
    }

    private static func bandButtonConfiguration(title: String) -> UIButton.Configuration {
        var configuration = UIButton.Configuration.gray()
        configuration.title = title
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 9, bottom: 10, trailing: 9)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = .systemFont(ofSize: 13)
            return attributes
        }
        configuration.baseForegroundColor = .label
        return configuration
    }

    static func makeKey(color: UIColor) -> UIButton {
        let button = UIButton(type: .system)
        styleKey(button, color: color)
        return button
    }

    static func styleKey(_ button: UIButton, color: UIColor) {
        button.backgroundColor = color
        button.tintColor = .label
        button.setTitleColor(.label, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 16)
        button.layer.cornerRadius = 6
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOpacity = 0.3
        button.layer.shadowOffset = CGSize(width: 0, height: 1)
        button.layer.shadowRadius = 0
    }

    private static func makeRing(alpha: CGFloat, cornerRadius: CGFloat) -> UIView {
        let ring = UIView()
        ring.backgroundColor = UIColor.systemGray.withAlphaComponent(alpha)
        ring.layer.cornerRadius = cornerRadius
        ring.isUserInteractionEnabled = false
        ring.isHidden = true
        return ring
    }

    private static func dynamic(light: UIColor, dark: UIColor) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }
}
