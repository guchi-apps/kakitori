import UIKit

/// キーボードの面。最後に使った面を覚えて、次に開いたときに出す
enum KeyboardFace: String {
    case voice, kana, alphabet, number
    /// 英字配列の数字・記号
    case alphabetNumber
}

/// 声以外の面のキーが押されたときに `KeyboardViewController` へ伝える操作
enum KeyAction {
    /// かなのキー
    case kana(String)
    /// そのまま入力する文字
    case text(String)
    /// 削除キーを押した・離した（または滑らせ始めた）。
    /// 離した位置で続けて、`deleteTap`（1 文字）・`deleteLine`（左へ滑らせた）・
    /// `deleteAll`（左へ滑らせてから上へ動かした）のどれかを送る
    case deleteDown, deleteUp, deleteTap, deleteLine, deleteAll
    case space, enter
    /// 「空白」を左へフリックした（全角スペース）
    case fullWidthSpace
    /// ◀▶ を押した・離した
    case cursorDown(Int), cursorUp
    /// 小書き・濁点・半濁点の切り替え
    case modify
    case switchFace(KeyboardFace)
}

/// 声の面。上から、文字起こしの帯（下の段に整形のモード・コピー・認識結果に戻す・取り消し）・話すボタン・基本キー。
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
    let copyButton = UIButton(configuration: .gray())
    let modeButton = UIButton(configuration: .plain())
    let undoButton = UIButton(configuration: .gray())
    let restoreButton = UIButton(configuration: .gray())
    let globeButton = KeyboardView.makeKey(color: KeyboardView.keyColor)
    let spaceButton = KeyboardView.makeKey(color: KeyboardView.keyColor)
    let deleteButton = DeleteKey()
    let returnButton = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)
    let kanaButton = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)
    let alphabetButton = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)

    /// 長押しの一覧でモードを選んだときに呼ぶ
    var onSelectMode: ((PolishMode) -> Void)?
    /// 一覧に ✓ を付けたモード
    private var menuMode: PolishMode?
    private let bandLabel = UILabel()
    /// 録音中にボタンの中へ出す、停止の印と音の波
    private let stopMark = UIImageView(image: UIImage(systemName: "stop.fill"))
    private let waveform = WaveformView()
    private lazy var recordingContent = UIStackView(arrangedSubviews: [stopMark, waveform])
    private lazy var bandText = BandTextView(label: bandLabel)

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
        // 案内に替わったら、次の文はまた末尾から見せる
        if style == .hint || style == .cue { bandText.followsEnd = true }
        defer { bandText.textChanged() }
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

    /// 録音中の文を、整えた文と、まだ整えていない続き（灰色）に分けて出す
    func showTranscript(polished: String, rest: String) {
        let font = UIFont.systemFont(ofSize: 15)
        let text = NSMutableAttributedString(
            string: polished, attributes: [.font: font, .foregroundColor: UIColor.label])
        text.append(NSAttributedString(
            string: rest, attributes: [.font: font, .foregroundColor: UIColor.secondaryLabel]))
        bandLabel.attributedText = text
        bandText.textChanged()
    }

    /// 帯の左下に、いまの整形のモードを出す。nil なら隠す
    func showMode(_ mode: PolishMode?, isEnabled: Bool) {
        modeButton.isHidden = mode == nil
        modeButton.isEnabled = isEnabled
        guard let mode else { return }
        modeButton.configuration?.title = mode.title
        modeButton.configuration?.image = UIImage(systemName: mode.symbol)
        modeButton.accessibilityLabel = "整形のモード"
        modeButton.accessibilityValue = mode.title
        modeButton.accessibilityHint = "タップすると「\(mode.next.title)」に切り替えます。長押しで一覧から選べます"
        // 開いている一覧が描き直しで閉じないように、モードが替わったときだけ作り直す
        guard menuMode != mode else { return }
        menuMode = mode
        modeButton.menu = UIMenu(children: PolishMode.allCases.map { item in
            UIAction(title: item.title, image: UIImage(systemName: item.symbol),
                     state: item == mode ? .on : .off) { [weak self] _ in self?.onSelectMode?(item) }
        })
    }

    func showMic(_ title: String, symbol: String?, style: MicStyle) {
        var configuration = UIButton.Configuration.filled()
        configuration.cornerStyle = .capsule
        // 録音中は、文字の代わりに停止の印と波を重ねて出す（`title` は読み上げにだけ使う）
        let recording = style == .recording
        configuration.title = recording ? nil : title
        configuration.image = recording ? nil : symbol.flatMap { UIImage(systemName: $0) }
        configuration.imagePadding = 8
        configuration.showsActivityIndicator = style == .busy
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = .boldSystemFont(ofSize: 17)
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
        recordingContent.isHidden = !recording
        stopMark.isHidden = symbol != "stop.fill"
        if !recording { waveform.reset() }
    }

    /// マイクに入っている音の大きさ（0...1）を波に足す
    func setLevel(_ level: CGFloat) {
        waveform.add(min(max(level, 0), 1))
    }

    // MARK: - 組み立て

    private func build() {
        deleteButton.givesFeedback = false
        // 帯の上の段: 3 行分。長い文は末尾（いま話しているところ）を見せ、上へスクロールして読み返せる
        bandText.heightAnchor.constraint(
            equalToConstant: ceil(UIFont.systemFont(ofSize: 15).lineHeight * 3)).isActive = true

        // 下の段: 左に整形のモード、右にコピー・認識結果に戻す・取り消し
        var mode = UIButton.Configuration.plain()
        mode.imagePadding = 5
        mode.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        mode.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 0, bottom: 10, trailing: 10)
        mode.baseForegroundColor = .label
        mode.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = .systemFont(ofSize: 13, weight: .semibold)
            return attributes
        }
        modeButton.configuration = mode
        // タップは順送りのまま、長押しで一覧を出す。並びは出る向きによらず「会話・メモ・Issue」
        modeButton.showsMenuAsPrimaryAction = false
        modeButton.preferredMenuElementOrder = .fixed
        for button in [copyButton, restoreButton, undoButton] {
            button.configuration = Self.bandButtonConfiguration()
        }
        for button in [modeButton, copyButton, restoreButton, undoButton] {
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        Self.setBandButton(copyButton, title: "コピー", symbol: "doc.on.doc", label: "コピー")
        Self.setBandButton(restoreButton, title: "原文", symbol: "waveform", label: "認識結果に戻す")
        Self.setBandButton(undoButton, title: "取消", symbol: "arrow.uturn.backward", label: "取り消し")
        copyButton.isHidden = true
        restoreButton.isHidden = true

        let buttonRow = UIStackView(arrangedSubviews: [modeButton, UIView(), copyButton, restoreButton, undoButton])
        buttonRow.spacing = 6
        buttonRow.alignment = .center
        let bandContent = UIStackView(arrangedSubviews: [bandText, buttonRow])
        bandContent.axis = .vertical
        bandContent.isLayoutMarginsRelativeArrangement = true
        bandContent.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 6, trailing: 8)
        let band = UIView()
        band.backgroundColor = Self.bandColor
        band.layer.cornerRadius = 10
        pin(bandContent, to: band)

        let micArea = UIView()
        for view in [micButton, recordingContent] {
            view.translatesAutoresizingMaskIntoConstraints = false
            micArea.addSubview(view)
        }
        stopMark.tintColor = .white
        stopMark.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 14)
        recordingContent.spacing = 12
        recordingContent.alignment = .center
        recordingContent.isUserInteractionEnabled = false
        recordingContent.isHidden = true
        NSLayoutConstraint.activate([
            micButton.centerXAnchor.constraint(equalTo: micArea.centerXAnchor),
            micButton.centerYAnchor.constraint(equalTo: micArea.centerYAnchor),
            micButton.widthAnchor.constraint(equalToConstant: 180),
            micButton.heightAnchor.constraint(equalToConstant: 52),
            recordingContent.centerXAnchor.constraint(equalTo: micButton.centerXAnchor),
            recordingContent.centerYAnchor.constraint(equalTo: micButton.centerYAnchor),
        ])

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
            band.heightAnchor.constraint(equalToConstant: 104),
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

    /// 帯のボタンの中身を入れ替える。表示は短くし、`label` は読み上げに使う
    static func setBandButton(_ button: UIButton, title: String, symbol: String, label: String) {
        button.configuration?.title = title
        button.configuration?.image = UIImage(systemName: symbol)
        button.accessibilityLabel = label
    }

    /// アイコンの右に短い文字を置く
    private static func bandButtonConfiguration() -> UIButton.Configuration {
        var configuration = UIButton.Configuration.gray()
        configuration.imagePadding = 4
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 12)
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 8, bottom: 10, trailing: 8)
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

    private static func dynamic(light: UIColor, dark: UIColor) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }
}

/// 帯の文。末尾を見せ続け、上へスクロールしている間だけ位置を保つ。一番下まで戻すと、また末尾を追う（#195）
private final class BandTextView: UIScrollView, UIScrollViewDelegate {
    private let label: UILabel
    var followsEnd = true

    private var measuredWidth: CGFloat?

    init(label: UILabel) {
        self.label = label
        super.init(frame: .zero)
        label.numberOfLines = 0
        addSubview(label)
        scrollsToTop = false
        contentInsetAdjustmentBehavior = .never
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    /// 文を替えた後に呼ぶ
    func textChanged() {
        measuredWidth = nil
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // スクロールのたびに呼ばれるので、文か幅が変わったときだけ測る
        if measuredWidth != bounds.width {
            measuredWidth = bounds.width
            let height = label.sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height
            label.frame = CGRect(x: 0, y: 0, width: bounds.width, height: ceil(height))
            contentSize = label.frame.size
        }
        guard !isTracking, !isDragging, !isDecelerating else { return }
        // 整えて文が短くなったときに、下の余白を見せない
        let offset = followsEnd ? endOffset : min(contentOffset.y, endOffset)
        if contentOffset.y != offset { contentOffset.y = offset }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard isTracking || isDragging || isDecelerating else { return }
        followsEnd = contentOffset.y >= endOffset - 4
    }

    private var endOffset: CGFloat { max(0, contentSize.height - bounds.height) }
}

/// 今の声の大きさに合わせて、縦棒全体がその場で波打つ
private final class WaveformView: UIView {
    private static let count = 17
    private static let barWidth: CGFloat = 3
    private static let gap: CGFloat = 3
    private static let height: CGFloat = 28

    private let bars = (0..<WaveformView.count).map { _ in CALayer() }
    private var level: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        for bar in bars {
            bar.backgroundColor = UIColor.white.cgColor
            bar.cornerRadius = Self.barWidth / 2
            layer.addSublayer(bar)
        }
        draw()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override var intrinsicContentSize: CGSize {
        CGSize(width: CGFloat(Self.count) * (Self.barWidth + Self.gap) - Self.gap, height: Self.height)
    }

    /// 大きくなるときはすぐ、小さくなるときは少し残して下げる
    func add(_ new: CGFloat) {
        // 普通の話し声でもよく動くように、小さい音を持ち上げる
        level = max(pow(new, 0.6), level * 0.7)
        draw()
    }

    func reset() {
        level = 0
        draw()
    }

    private func draw() {
        CATransaction.begin()
        // 指定しないと 0.25 秒かけて変わり、声より遅れて見える
        CATransaction.setAnimationDuration(0.06)
        for (index, bar) in bars.enumerated() {
            // 中央ほど高い山にして、棒ごとに少し揺らす
            let shape = sin(CGFloat(index + 1) / CGFloat(Self.count + 1) * .pi)
            let height = Self.barWidth
                + (Self.height - Self.barWidth) * level * shape * CGFloat.random(in: 0.55...1)
            bar.frame = CGRect(x: CGFloat(index) * (Self.barWidth + Self.gap), y: (Self.height - height) / 2,
                               width: Self.barWidth, height: height)
        }
        CATransaction.commit()
    }
}
