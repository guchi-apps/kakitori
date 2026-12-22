import UIKit

/// 12 キーの 1 つ。`characters` は中央・左・上・右・下の順
struct FlickKey {
    let title: String
    let characters: [String]
    /// 同じキーを続けてタップしたときに回る文字。空なら連打は毎回中央の文字を入れる
    var toggles: [String] = []

    /// かなのキー。読みとして変換する
    static let kana: [[FlickKey]] = [
        [row("あ", "あいうえお"), row("た", "たちつてと"), row("ま", "まみむめも")],
        [row("か", "かきくけこ"), row("な", "なにぬねの"), FlickKey(
            title: "や", characters: ["や", "「", "ゆ", "」", "よ"], toggles: ["や", "ゆ", "よ"]),
         row("わ", "わをんー〜", toggles: "わをんー")],
        [row("さ", "さしすせそ"), row("は", "はひふへほ"), row("ら", "らりるれろ"),
         row("、。?!", "、。？！…", toggles: "、。？！")],
    ]

    /// 数字・記号のキー。左の列から順
    static let number: [[FlickKey]] = [
        [row("1", "1@#&_"), row("4", "4*・|\\"), row("7", "7:;「」"), row("()[]", "()[]")],
        [row("2", "2¥$€£"), row("5", "5+×÷="), row("8", "8\"'`〒"), row("0", "0☆♪→←")],
        [row("3", "3%°^~"), row("6", "6<>{}"), row("9", "9?!〜…"), row(".,-/", ".,-/")],
    ]

    private static func row(_ title: String, _ characters: String, toggles: String? = nil) -> FlickKey {
        let characters = characters.map(String.init)
        return FlickKey(title: title, characters: characters,
                        toggles: toggles?.map(String.init) ?? characters)
    }
}

/// タップとフリックを見分けるキー。指を離したときに選んだ方向を返す
final class FlickButton: UIControl {
    /// 0: 中央、1: 左、2: 上、3: 右、4: 下
    var onCommit: ((Int) -> Void)?
    var onBegin: (() -> Void)?

    let key: FlickKey
    private let label = UILabel()
    private var start = CGPoint.zero
    private var direction = 0
    private var isActive = false
    private var guides: [UILabel] = []
    private static let threshold: CGFloat = 18

    init(key: FlickKey) {
        self.key = key
        super.init(frame: .zero)
        backgroundColor = KeyboardView.keyColor
        layer.cornerRadius = 6
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.3
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.shadowRadius = 0
        label.text = key.title
        label.font = .systemFont(ofSize: key.title.count > 1 ? 17 : 22)
        label.textColor = .label
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        isAccessibilityElement = true
        accessibilityLabel = key.title
        accessibilityTraits = .keyboardKey
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        onBegin?()
        isActive = true
        start = touch.location(in: self)
        direction = 0
        showGuides()
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard isActive else { return false }
        direction = direction(to: touch.location(in: self))
        highlightGuides()
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        if let touch { direction = direction(to: touch.location(in: self)) }
        commit()
    }

    override func cancelTracking(with event: UIEvent?) {
        isActive = false
        hideGuides()
    }

    /// VoiceOver のダブルタップは中央の文字を入れる
    override func accessibilityActivate() -> Bool {
        onCommit?(0)
        return true
    }

    /// 指を離す前に次のキーが押されたときも呼ばれ、打った順が入れ替わらないようにする
    func commit() {
        guard isActive else { return }
        isActive = false
        hideGuides()
        onCommit?(key.characters.indices.contains(direction) ? direction : 0)
    }

    private func direction(to point: CGPoint) -> Int {
        let dx = point.x - start.x
        let dy = point.y - start.y
        guard max(abs(dx), abs(dy)) >= Self.threshold else { return 0 }
        if abs(dx) > abs(dy) { return dx < 0 ? 1 : 3 }
        return dy < 0 ? 2 : 4
    }

    private func showGuides() {
        guard let container = superview?.superview?.superview else { return }
        let base = convert(bounds, to: container)
        let offsets: [(CGFloat, CGFloat)] = [(0, 0), (-1, 0), (0, -1), (1, 0), (0, 1)]
        guides = zip(key.characters, offsets).map { character, offset in
            let guide = UILabel(frame: base.offsetBy(dx: offset.0 * base.width, dy: offset.1 * base.height))
            guide.text = character
            guide.font = .systemFont(ofSize: 22)
            guide.textAlignment = .center
            guide.layer.cornerRadius = 6
            guide.clipsToBounds = true
            container.addSubview(guide)
            return guide
        }
        highlightGuides()
    }

    private func highlightGuides() {
        for (index, guide) in guides.enumerated() {
            guide.backgroundColor = index == direction ? .systemBlue : KeyboardView.keyColor
            guide.textColor = index == direction ? .white : .label
        }
    }

    private func hideGuides() {
        guides.forEach { $0.removeFromSuperview() }
        guides = []
    }
}

/// 変換候補の帯。候補は 1 文字ごとに 350 件ほど入れ替わるので、見えている分だけセルを作って使い回す
/// （全件のボタンを作り直すと、1 文字ごとに入力が止まる。#94）
final class CandidateBar: UICollectionView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    static let height: CGFloat = 38
    var onSelect: ((Int) -> Void)?

    private var texts: [String] = []
    private var selected: Int?
    private var font = UIFont.preferredFont(forTextStyle: .body)

    init() {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 2
        super.init(frame: .zero, collectionViewLayout: layout)
        backgroundColor = .clear
        showsHorizontalScrollIndicator = false
        register(Cell.self, forCellWithReuseIdentifier: Cell.identifier)
        dataSource = self
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    func show(_ texts: [String], selected: Int?) {
        // 空のまま呼ばれることも多い（面の切り替え・確定のあと）
        if texts.isEmpty, self.texts.isEmpty { return }
        self.texts = texts
        self.selected = selected
        font = .preferredFont(forTextStyle: .body)
        reloadData()
        layoutIfNeeded()
        if let selected, let frame = layoutAttributesForItem(at: IndexPath(item: selected, section: 0))?.frame {
            scrollRectToVisible(frame, animated: false)
        } else {
            contentOffset = .zero
        }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        texts.count
    }

    func collectionView(_ collectionView: UICollectionView,
                        cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = dequeueReusableCell(withReuseIdentifier: Cell.identifier, for: indexPath)
        (cell as? Cell)?.show(texts[indexPath.item], font: font, selected: indexPath.item == selected)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        let width = (texts[indexPath.item] as NSString).size(withAttributes: [.font: font]).width
        return CGSize(width: ceil(width) + Cell.inset * 2, height: Self.height)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        deselectItem(at: indexPath, animated: false)
        onSelect?(indexPath.item)
    }

    private final class Cell: UICollectionViewCell {
        static let identifier = "candidate"
        static let inset: CGFloat = 12
        private let label = UILabel()

        override init(frame: CGRect) {
            super.init(frame: frame)
            label.textColor = .label
            label.textAlignment = .center
            label.frame = contentView.bounds
            label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            contentView.addSubview(label)
            contentView.layer.cornerRadius = 6
            isAccessibilityElement = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

        override var isHighlighted: Bool {
            didSet { label.alpha = isHighlighted ? 0.4 : 1 }
        }

        func show(_ text: String, font: UIFont, selected: Bool) {
            label.text = text
            label.font = font
            contentView.backgroundColor = selected ? KeyboardView.keyColor : .clear
            accessibilityLabel = text
            accessibilityTraits = selected ? [.button, .selected] : .button
        }
    }
}

/// フリックの面（かな、または数字・記号）。上が変換候補の帯、下が 5 列 × 4 段のキー
final class FlickPadView: UIView {
    enum Kind { case kana, number }

    var onAction: ((KeyAction) -> Void)?
    var onSelectCandidate: ((Int) -> Void)?
    let globeButton = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)

    private let kind: Kind
    private let candidateBar = CandidateBar()
    private let hintLabel = UILabel()
    private let spaceButton = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)
    private let returnButton = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)
    private var modifyButton: UIButton?
    private weak var activeKey: FlickButton?
    private var lastTap: (title: String, index: Int, date: Date)?
    private static let toggleInterval: TimeInterval = 1

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    /// 次のタップは新しい文字にする（ほかの操作をした・候補を確定した）
    func endToggle() { lastTap = nil }

    func showCandidates(_ texts: [String], selected: Int?, composing: Bool) {
        // 面の切り替えなどのアニメーションの中で呼ばれても、文字を重ねたり薄くしたりせずに差し替える
        UIView.performWithoutAnimation {
            hintLabel.isHidden = composing || kind == .number
            candidateBar.show(texts, selected: selected)
            spaceButton.setTitle(composing ? "次候補" : "空白", for: .normal)
            returnButton.setTitle(composing ? "確定" : "改行", for: .normal)
            returnButton.backgroundColor = composing ? .systemBlue : KeyboardView.functionKeyColor
            returnButton.setTitleColor(composing ? .white : .label, for: .normal)
            modifyButton?.setTitle(composing ? "小゛゜" : "^_^", for: .normal)
            [spaceButton, returnButton, modifyButton].forEach { $0?.layoutIfNeeded() }
        }
    }

    private func build() {
        let bar = UIView()
        candidateBar.onSelect = { [weak self] in self?.onSelectCandidate?($0) }
        hintLabel.text = kind == .kana ? "ひらがなを打つと、ここに変換候補が出ます" : ""
        hintLabel.font = .systemFont(ofSize: 13)
        hintLabel.textColor = .secondaryLabel
        for view in [candidateBar, hintLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(view)
        }

        let keys = kind == .kana ? FlickKey.kana : FlickKey.number
        let columns = keys.map { $0.map(makeFlickButton) }

        let voice = functionKey(" 声") { .switchFace(.voice) }
        voice.setImage(UIImage(systemName: "mic.fill"), for: .normal)
        voice.accessibilityLabel = "声の入力"
        let first = kind == .kana
            ? functionKey("123") { .switchFace(.number) }
            : functionKey("かな") { .switchFace(.kana) }
        let abc = functionKey("ABC") { .switchFace(.alphabet) }
        globeButton.setImage(UIImage(systemName: "globe"), for: .normal)
        globeButton.accessibilityLabel = "次のキーボード"
        let left = functionKey("◀") { .cursor(-1) }
        left.accessibilityLabel = "カーソルを左へ"
        let right = functionKey("▶") { .cursor(1) }
        right.accessibilityLabel = "カーソルを右へ"
        let cursorRow = row([globeButton, left, right])
        cursorRow.spacing = 3

        let delete = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)
        delete.setImage(UIImage(systemName: "delete.left"), for: .normal)
        delete.accessibilityLabel = "削除"
        delete.addAction(UIAction { [weak self] _ in self?.send(.deleteDown) }, for: .touchDown)
        delete.addAction(UIAction { [weak self] _ in self?.send(.deleteUp) },
                         for: [.touchUpInside, .touchUpOutside, .touchCancel])
        spaceButton.setTitle("空白", for: .normal)
        spaceButton.addAction(UIAction { [weak self] _ in self?.send(.space) }, for: .touchUpInside)
        returnButton.setTitle("改行", for: .normal)
        returnButton.addAction(UIAction { [weak self] _ in self?.send(.enter) }, for: .touchUpInside)

        // 左列・かな 3 列・右列。4 段目は左から「小゛゜」か空き、わ、、。?!
        var middle = columns
        if kind == .kana {
            let modify = KeyboardView.makeKey(color: KeyboardView.keyColor)
            modify.setTitle("^_^", for: .normal)
            modify.addAction(UIAction { [weak self] _ in self?.send(.modify) }, for: .touchUpInside)
            modifyButton = modify
            middle[0].append(modify)
        }
        let leftColumn = column([voice, first, abc, cursorRow])
        let middleColumns = middle.map { column($0) }
        let rightColumn = UIStackView(arrangedSubviews: [delete, spaceButton, returnButton])
        rightColumn.axis = .vertical
        rightColumn.spacing = 6

        let grid = row([leftColumn] + middleColumns + [rightColumn])
        let stack = UIStackView(arrangedSubviews: [bar, grid])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            bar.heightAnchor.constraint(equalToConstant: CandidateBar.height),
            delete.heightAnchor.constraint(equalTo: spaceButton.heightAnchor),
            returnButton.heightAnchor.constraint(equalTo: delete.heightAnchor, multiplier: 2, constant: 6),

            candidateBar.topAnchor.constraint(equalTo: bar.topAnchor),
            candidateBar.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            candidateBar.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            candidateBar.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            hintLabel.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            hintLabel.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 8),
        ])
        showCandidates([], selected: nil, composing: false)
    }

    private func makeFlickButton(_ key: FlickKey) -> UIView {
        let button = FlickButton(key: key)
        button.onBegin = { [weak self, weak button] in
            if self?.activeKey !== button { self?.activeKey?.commit() }
            self?.activeKey = button
        }
        button.onCommit = { [weak self] direction in self?.commit(key, direction: direction) }
        return button
    }

    private func commit(_ key: FlickKey, direction: Int) {
        if kind == .number {
            onAction?(.text(key.characters[direction]))
            return
        }
        var index = 0
        var toggled = false
        if direction == 0, !key.toggles.isEmpty, let last = lastTap, last.title == key.title,
           Date().timeIntervalSince(last.date) < Self.toggleInterval {
            index = (last.index + 1) % key.toggles.count
            toggled = true
        }
        // フリックした文字は連打の起点にしない
        lastTap = direction == 0 ? (key.title, index, Date()) : nil
        let character = direction == 0 && !key.toggles.isEmpty ? key.toggles[index] : key.characters[direction]
        onAction?(.kana(character, toggled: toggled))
    }

    private func send(_ action: KeyAction) {
        activeKey?.commit()
        endToggle()
        onAction?(action)
    }

    private func functionKey(_ title: String, action: @escaping () -> KeyAction) -> UIButton {
        let button = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 15)
        button.addAction(UIAction { [weak self] _ in self?.send(action()) }, for: .touchUpInside)
        return button
    }

    private func column(_ views: [UIView]) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = .vertical
        stack.spacing = 6
        stack.distribution = .fillEqually
        return stack
    }

    private func row(_ views: [UIView]) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.spacing = 6
        stack.distribution = .fillEqually
        return stack
    }
}
