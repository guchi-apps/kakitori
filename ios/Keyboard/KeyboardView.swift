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
    /// 「選んだ文に声で指示」
    case editSelection
    /// かな面の一覧で選んだ登録（#261）
    case recall(String)
}

/// 声の面。上から、文字起こしの帯（下の段に整形のモード・コピー・認識結果に戻す・取り消し）・話すボタン・基本キー。
/// 状態は持たず、`KeyboardViewController` が `showBand` と `showMic` で反映する。
final class KeyboardView: UIView {
    enum BandStyle {
        case hint, cue, transcript, settled
    }

    enum MicStyle {
        case idle, busy, recording
        /// 「声で指示」の隣に並べる
        case secondary
    }

    static let height: CGFloat = 260

    /// この面がいま必要とする高さ。指示の結果を出す間は帯を広げる分だけ高くする（#288）
    var preferredHeight: CGFloat { resultRow.isHidden ? Self.height : Self.height + Self.resultExtra }

    let micButton = UIButton(configuration: .filled())
    /// 「声で指示」。文を選んでいるときと、指示を聞き取っている間だけ出す（#198）
    let editButton = UIButton(configuration: .filled())
    /// 指示の結果を出している間の2つのボタン（#232）。左は「やめる」「閉じる」、右は「置き換える」「もう一度指示」
    let dismissButton = UIButton(configuration: .filled())
    let confirmButton = UIButton(configuration: .filled())
    let copyButton = UIButton(configuration: .gray())
    let modeButton = UIButton(configuration: .plain())
    let undoButton = UIButton(configuration: .gray())
    let restoreButton = UIButton(configuration: .gray())
    let globeButton = KeyboardView.makeKey(color: KeyboardView.keyColor)
    /// 帯の右上の角の「キーボードを隠す」（#368）
    let hideButton = KeyboardView.makeHideButton()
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
    /// 帯の左の線。選んだ文を扱っている間だけ出す
    private let editMark = UIView()
    /// 指示の間、モードの代わりに出す話し方の例と、話した指示
    private let exampleLabel = UILabel()
    private lazy var micWidth = micButton.widthAnchor.constraint(equalToConstant: 180)
    /// 頭から見せている文（選んだ文・指示の結果）
    private var shownFromStart: String?
    private lazy var micRow = UIStackView(arrangedSubviews: [micButton, editButton])
    private lazy var resultRow = UIStackView(arrangedSubviews: [dismissButton, confirmButton])
    private lazy var bandHeight = band.heightAnchor.constraint(equalToConstant: Self.bandHeight)
    private lazy var bandTextHeight = bandText.heightAnchor.constraint(equalToConstant: Self.bandTextHeight)
    private let band = UIView()
    private static let bandHeight: CGFloat = 104
    /// 帯の上の段は 3 行分
    private static let bandTextHeight = ceil(UIFont.systemFont(ofSize: 15).lineHeight * 3)
    /// 指示の結果を出すときに、帯を下へ広げる分
    private static let resultExtra: CGFloat = 42
    /// 録音中にボタンの中へ出す、停止の印と音の波
    private let stopMark = UIImageView(image: UIImage(systemName: "stop.fill"))
    private let waveform = WaveformView()
    private lazy var recordingContent = UIStackView(arrangedSubviews: [stopMark, waveform])
    private lazy var bandText = BandTextView(label: bandLabel)

    static let keyColor = dynamic(light: .white, dark: UIColor(white: 0.42, alpha: 1))
    static let functionKeyColor = dynamic(
        light: UIColor(red: 0.67, green: 0.69, blue: 0.74, alpha: 1), dark: UIColor(white: 0.28, alpha: 1))
    /// 選んだ文を直すときの色（浅葱）。本体アプリの配色（#208）とは別
    static let editColor = dynamic(light: UIColor(red: 0x17 / 255, green: 0x6B / 255, blue: 0x7D / 255, alpha: 1),
                                   dark: UIColor(red: 0x8A / 255, green: 0xD3 / 255, blue: 0xDD / 255, alpha: 1))
    private static let onEditColor = dynamic(
        light: .white, dark: UIColor(red: 0x0C / 255, green: 0x2A / 255, blue: 0x31 / 255, alpha: 1))
    private static let bandColor = dynamic(light: .white, dark: UIColor(white: 0.11, alpha: 1))

    override init(frame: CGRect) {
        super.init(frame: frame)
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    // MARK: - 反映

    func showBand(_ text: String, style: BandStyle) {
        // 案内に替わったら、次の文はまた末尾から見せる。選んだ文を頭から出していた後も同じ
        if shownFromStart != nil { bandText.followsEnd = true }
        shownFromStart = nil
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
        shownFromStart = nil
        let font = UIFont.systemFont(ofSize: 15)
        let text = NSMutableAttributedString(
            string: polished, attributes: [.font: font, .foregroundColor: UIColor.label])
        text.append(NSAttributedString(
            string: rest, attributes: [.font: font, .foregroundColor: UIColor.secondaryLabel]))
        bandLabel.attributedText = text
        bandText.textChanged()
    }

    /// 選んだ文を頭から出す
    func showSelection(_ selection: String) {
        // 2文以上の選択は途中が届かないことがあるので、文字数と全体は出さず、冒頭だけにする（#287）
        let isWhole = SelectionText.isSingleSentence(selection)
        let head = selection.prefix(20).split(whereSeparator: \.isNewline).first.map { "\($0)…" } ?? ""
        let text = Self.editCaption(isWhole ? "選択中 \(selection.count)文字\n" : "選択中（先に「コピー」してから指示）\n")
        text.append(NSAttributedString(string: isWhole ? selection : head, attributes: [
            .font: UIFont.systemFont(ofSize: 15), .foregroundColor: UIColor.label,
            .backgroundColor: Self.editColor.withAlphaComponent(0.14),
        ]))
        showFromStart(text)
    }

    /// 指示の結果（答え・直した文）を頭から出す
    func showResult(_ result: String, caption: String) {
        let text = Self.editCaption("\(caption)\n")
        text.append(NSAttributedString(string: result, attributes: [
            .font: UIFont.systemFont(ofSize: 15), .foregroundColor: UIColor.label,
        ]))
        showFromStart(text)
    }

    /// 案内と、まだ入力していない文。案内だけにすると、文が消えたように見える（#264）
    func showHeld(_ text: String, notice: String) {
        let band = NSMutableAttributedString(string: "\(notice)\n", attributes: [
            .font: UIFont.systemFont(ofSize: 13), .foregroundColor: UIColor.secondaryLabel,
        ])
        band.append(NSAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: 15), .foregroundColor: UIColor.label,
        ]))
        showFromStart(band)
    }

    private func showFromStart(_ text: NSAttributedString) {
        // 読み返すために動かした位置を、描き直しで戻さない
        guard shownFromStart != text.string else { return }
        shownFromStart = text.string
        bandLabel.attributedText = text
        bandText.showStart()
        bandText.textChanged()
    }

    /// 上の行に直す文の頭、その下に話した指示を出す
    func showInstruction(_ instruction: String, for selection: String, style: BandStyle) {
        shownFromStart = nil
        // 1 行に収まる長さにする
        let head = selection.prefix(20).split(whereSeparator: \.isNewline).joined(separator: " ")
        let text = Self.editCaption("選んだ文：\(head)\(selection.count > 20 ? "…" : "")\n")
        text.append(NSAttributedString(string: instruction, attributes: [
            .font: UIFont.systemFont(ofSize: style == .hint ? 13 : 15),
            .foregroundColor: style == .transcript ? UIColor.label : UIColor.secondaryLabel,
        ]))
        bandLabel.attributedText = text
        if style == .hint || style == .cue { bandText.followsEnd = true }
        bandText.textChanged()
    }

    private static func editCaption(_ text: String) -> NSMutableAttributedString {
        NSMutableAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: editColor,
        ])
    }

    /// 帯を、選んだ文を扱っている見た目にする。`note` は下の段の左に出す文
    func setEditing(_ editing: Bool, note: String?) {
        editMark.isHidden = !editing
        exampleLabel.isHidden = note == nil
        exampleLabel.text = note
    }

    /// 帯を広げて、指示の結果のボタンを出す。`confirm` が nil なら左のボタンだけ
    func showResultButtons(dismiss: String, confirm: String?, symbol: String) {
        setShowsResult(true)
        recordingContent.isHidden = true
        configure(dismissButton, title: dismiss, symbol: nil, style: .secondary, fontSize: 17)
        confirmButton.isHidden = confirm == nil
        guard let confirm else { return }
        configure(confirmButton, title: confirm, symbol: symbol, style: .idle, fontSize: 17)
    }

    private func setShowsResult(_ shows: Bool) {
        micRow.isHidden = shows
        resultRow.isHidden = !shows
        bandHeight.constant = Self.bandHeight + (shows ? Self.resultExtra : 0)
        bandTextHeight.constant = Self.bandTextHeight + (shows ? Self.resultExtra : 0)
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

    /// 話すボタン（`edits` なら「声で指示」）だけを出す
    func showMic(_ title: String, symbol: String?, style: MicStyle, edits: Bool = false) {
        setShowsResult(false)
        micButton.isHidden = edits
        editButton.isHidden = !edits
        micWidth.constant = 180
        configure(edits ? editButton : micButton, title: title, symbol: symbol, style: style, fontSize: 17)
        let recording = style == .recording
        recordingContent.isHidden = !recording
        stopMark.isHidden = symbol != "stop.fill"
        let color = edits ? Self.onEditColor.resolvedColor(with: traitCollection) : .white
        stopMark.tintColor = color
        waveform.setColor(color)
        if !recording { waveform.reset() }
    }

    /// 文を選んでいるとき。左は話した言葉での置き換え、右は声での編集
    func showSelectionButtons(replaceTitle: String, editTitle: String) {
        showMic(replaceTitle, symbol: "mic.fill", style: .busy)
        configure(micButton, title: replaceTitle, symbol: "mic.fill", style: .secondary, fontSize: 15)
        configure(editButton, title: editTitle, symbol: "pencil", style: .idle, fontSize: 17)
        micWidth.constant = 150
        editButton.isHidden = false
    }

    private func configure(_ button: UIButton, title: String, symbol: String?, style: MicStyle, fontSize: CGFloat) {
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
            attributes.font = .boldSystemFont(ofSize: fontSize)
            return attributes
        }
        switch style {
        case .idle:
            configuration.baseBackgroundColor = .label
            configuration.baseForegroundColor = .systemBackground
        case .busy, .secondary:
            configuration.baseBackgroundColor = Self.functionKeyColor
            configuration.baseForegroundColor = .label
        case .recording:
            configuration.baseBackgroundColor = .systemGray
            configuration.baseForegroundColor = .white
        }
        if button === editButton && style != .busy || button === confirmButton {
            configuration.baseBackgroundColor = Self.editColor
            configuration.baseForegroundColor = Self.onEditColor
        }
        button.configuration = configuration
        button.accessibilityLabel = title
    }

    /// マイクに入っている音の大きさ（0...1）を波に足す
    func setLevel(_ level: CGFloat) {
        waveform.add(min(max(level, 0), 1))
    }

    // MARK: - 組み立て

    private func build() {
        deleteButton.givesFeedback = false
        // 帯の上の段: 長い文は末尾（いま話しているところ）を見せ、上へスクロールして読み返せる
        bandTextHeight.isActive = true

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
        exampleLabel.font = .systemFont(ofSize: 12)
        exampleLabel.textColor = .secondaryLabel
        exampleLabel.adjustsFontSizeToFitWidth = true
        exampleLabel.minimumScaleFactor = 0.8
        exampleLabel.isHidden = true

        let buttonRow = UIStackView(arrangedSubviews: [
            modeButton, exampleLabel, UIView(), copyButton, restoreButton, undoButton,
        ])
        buttonRow.spacing = 6
        buttonRow.alignment = .center
        // 隠すボタンは文に重ねず、幅を分ける。出していない間は文が全幅を使う
        let textRow = UIStackView(arrangedSubviews: [bandText, hideButton])
        textRow.spacing = 4
        textRow.alignment = .top
        NSLayoutConstraint.activate([
            hideButton.widthAnchor.constraint(equalToConstant: 40),
            hideButton.heightAnchor.constraint(equalToConstant: 32),
        ])
        let bandContent = UIStackView(arrangedSubviews: [textRow, buttonRow])
        bandContent.axis = .vertical
        bandContent.isLayoutMarginsRelativeArrangement = true
        bandContent.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 6, trailing: 8)
        band.backgroundColor = Self.bandColor
        band.layer.cornerRadius = 10
        band.clipsToBounds = true
        pin(bandContent, to: band)
        editMark.backgroundColor = Self.editColor
        editMark.isHidden = true
        editMark.translatesAutoresizingMaskIntoConstraints = false
        band.addSubview(editMark)
        NSLayoutConstraint.activate([
            editMark.leadingAnchor.constraint(equalTo: band.leadingAnchor),
            editMark.topAnchor.constraint(equalTo: band.topAnchor),
            editMark.bottomAnchor.constraint(equalTo: band.bottomAnchor),
            editMark.widthAnchor.constraint(equalToConstant: 4),
        ])

        let micArea = UIView()
        editButton.isHidden = true
        micRow.spacing = 10
        resultRow.spacing = 10
        resultRow.isHidden = true
        for view in [micRow, resultRow, recordingContent] {
            view.translatesAutoresizingMaskIntoConstraints = false
            micArea.addSubview(view)
        }
        stopMark.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 14)
        recordingContent.spacing = 12
        recordingContent.alignment = .center
        recordingContent.isUserInteractionEnabled = false
        recordingContent.isHidden = true
        NSLayoutConstraint.activate([
            micRow.centerXAnchor.constraint(equalTo: micArea.centerXAnchor),
            micRow.centerYAnchor.constraint(equalTo: micArea.centerYAnchor),
            micRow.heightAnchor.constraint(equalToConstant: 52),
            micWidth,
            editButton.widthAnchor.constraint(equalToConstant: 180),
            resultRow.centerXAnchor.constraint(equalTo: micArea.centerXAnchor),
            resultRow.centerYAnchor.constraint(equalTo: micArea.centerYAnchor),
            resultRow.heightAnchor.constraint(equalToConstant: 52),
            dismissButton.widthAnchor.constraint(equalToConstant: 150),
            confirmButton.widthAnchor.constraint(equalToConstant: 180),
            // 録音中に出ているのは、どちらか 1 つだけ
            recordingContent.centerXAnchor.constraint(equalTo: micRow.centerXAnchor),
            recordingContent.centerYAnchor.constraint(equalTo: micRow.centerYAnchor),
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
            bandHeight,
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

    /// 全部の面の右上に置く「キーボードを隠す」。帯が空いているときだけ出す（#368）
    static func makeHideButton() -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "keyboard.chevron.compact.down"), for: .normal)
        button.tintColor = .label
        button.accessibilityLabel = "キーボードを隠す"
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    /// 声以外の面で文を選んだときに、キーの上に出すボタン
    static func makeEditStrip() -> UIButton {
        var configuration = UIButton.Configuration.filled()
        configuration.title = "選んだ文に声で指示"
        configuration.image = UIImage(systemName: "pencil")
        configuration.imagePadding = 6
        configuration.baseBackgroundColor = editColor
        configuration.baseForegroundColor = onEditColor
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = .boldSystemFont(ofSize: 15)
            return attributes
        }
        let button = UIButton(configuration: configuration)
        button.isHidden = true
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    static func makeKey(color: UIColor) -> UIButton {
        let button = KeyButton(type: .system)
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

    /// 末尾ではなく、頭から見せる
    func showStart() {
        followsEnd = false
        contentOffset = .zero
    }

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

    func setColor(_ color: UIColor) {
        for bar in bars { bar.backgroundColor = color.cgColor }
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
