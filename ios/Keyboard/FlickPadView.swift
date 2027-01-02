import UIKit

/// 12 キーの 1 つ。`characters` は中央・左・上・右・下の順
struct FlickKey {
    let title: String
    let characters: [String]

    /// かなのキー。読みとして変換する
    static let kana: [[FlickKey]] = [
        [row("あ", "あいうえお"), row("た", "たちつてと"), row("ま", "まみむめも")],
        [row("か", "かきくけこ"), row("な", "なにぬねの"), FlickKey(title: "や", characters: ["や", "「", "ゆ", "」", "よ"]),
         row("わ", "わをんー〜")],
        [row("さ", "さしすせそ"), row("は", "はひふへほ"), row("ら", "らりるれろ"),
         row("、。?!", "、。？！…")],
    ]

    /// 数字・記号のキー。左の列から順
    static let number: [[FlickKey]] = [
        [row("1", "1@#&_"), row("4", "4*・|\\"), row("7", "7:;「」"), row("()[]", "()[]")],
        [row("2", "2¥$€£"), row("5", "5+×÷="), row("8", "8\"'`〒"), row("0", "0☆♪→←")],
        [row("3", "3%°^~"), row("6", "6<>{}"), row("9", "9?!〜…"), row(".,-/", ".,-/")],
    ]

    private static func row(_ title: String, _ characters: String) -> FlickKey {
        FlickKey(title: title, characters: characters.map(String.init))
    }
}

/// タップとフリックを見分けるキー。指を離したときに選んだ方向を返す
final class FlickButton: UIControl {
    /// 0: 中央、1: 左、2: 上、3: 右、4: 下
    var onCommit: ((Int) -> Void)?
    var onBegin: (() -> Void)?

    let key: FlickKey
    private let label = UILabel()
    /// 数字の下に並べる、左・上・右・下へフリックすると入る記号
    private let hintLabel = UILabel()
    /// `label` と `hintLabel` を重ねて中央に置く
    private let face = UIStackView()
    private var start = CGPoint.zero
    private var direction = 0
    private var isActive = false
    private var bubble: FlickBubbleView?
    private static let threshold: CGFloat = 18

    init(key: FlickKey, showsHint: Bool) {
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
        hintLabel.text = key.characters.dropFirst().joined(separator: " ")
        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = .label
        hintLabel.alpha = 0.8
        hintLabel.textAlignment = .center
        hintLabel.isHidden = !showsHint
        face.addArrangedSubview(label)
        face.addArrangedSubview(hintLabel)
        face.axis = .vertical
        face.alignment = .center
        // 触れた位置がこのビューになると、キーがタッチを追えない
        face.isUserInteractionEnabled = false
        face.translatesAutoresizingMaskIntoConstraints = false
        addSubview(face)
        NSLayoutConstraint.activate([
            face.centerXAnchor.constraint(equalTo: centerXAnchor),
            face.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        isAccessibilityElement = true
        accessibilityLabel = key.title
        accessibilityTraits = .keyboardKey
        // VoiceOver はフリックできないので、中央以外の文字はアクションから選ぶ
        accessibilityCustomActions = key.characters.indices.dropFirst().map { index in
            UIAccessibilityCustomAction(name: key.characters[index]) { [weak self] _ in
                self?.onCommit?(index)
                return true
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        onBegin?()
        isActive = true
        start = touch.location(in: self)
        direction = 0
        KeyFeedback.press(self)
        showDirection()
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard isActive else { return false }
        let next = direction(to: touch.location(in: self))
        if next != direction {
            direction = next
            showDirection()
        }
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        if let touch { direction = direction(to: touch.location(in: self)) }
        commit()
    }

    override func cancelTracking(with event: UIEvent?) {
        isActive = false
        restoreKey()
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
        restoreKey()
        onCommit?(key.characters.indices.contains(direction) ? direction : 0)
    }

    private func direction(to point: CGPoint) -> Int {
        let dx = point.x - start.x
        let dy = point.y - start.y
        guard max(abs(dx), abs(dy)) >= Self.threshold else { return 0 }
        if abs(dx) > abs(dy) { return dx < 0 ? 1 : 3 }
        return dy < 0 ? 2 : 4
    }

    /// 触れただけ（と文字の無い向き）はキーの色を変える。フリックしたら向きの 1 文字を出して、キーは空白にする
    private func showDirection() {
        bubble?.removeFromSuperview()
        bubble = nil
        guard direction > 0, key.characters.indices.contains(direction) else {
            backgroundColor = .systemBlue
            label.textColor = .white
            hintLabel.textColor = .white
            face.isHidden = false
            return
        }
        backgroundColor = KeyboardView.functionKeyColor
        face.isHidden = true
        var container: UIView = self
        while let parent = container.superview, !(container is FlickPadView) { container = parent }
        let view = FlickBubbleView(character: key.characters[direction], direction: direction,
                                   key: convert(bounds, to: container), within: container.bounds)
        container.addSubview(view)
        bubble = view
    }

    private func restoreKey() {
        bubble?.removeFromSuperview()
        bubble = nil
        backgroundColor = KeyboardView.keyColor
        label.textColor = .label
        hintLabel.textColor = .label
        face.isHidden = false
    }
}

/// 「空白」キー。タップは半角スペース、左へフリックすると全角スペースを入れる（指を戻せば半角。#190）
final class SpaceKey: KeyButton {
    var onAction: ((KeyAction) -> Void)?
    var onBegin: (() -> Void)?
    /// 変換中（「次候補」）は、フリックしてもタップと同じにする
    var isFlickEnabled = true {
        didSet {
            accessibilityCustomActions = isFlickEnabled ? [UIAccessibilityCustomAction(name: "全角スペース") { [weak self] _ in
                self?.onAction?(.fullWidthSpace)
                return true
            }] : []
            if !isFlickEnabled { showFlick(false) }
        }
    }

    private static let threshold: CGFloat = 18
    private var start = CGPoint.zero
    private var bubble: FlickBubbleView?

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        onBegin?()
        start = touch.location(in: self)
        KeyFeedback.press(self)
        backgroundColor = .systemBlue
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        showFlick(isFlick(to: touch.location(in: self)))
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        let isFlicked = touch.map { isFlick(to: $0.location(in: self)) } ?? false
        restoreKey()
        if isFlicked {
            onAction?(.fullWidthSpace)
        } else if isTouchInside {
            onAction?(.space)
        }
    }

    override func cancelTracking(with event: UIEvent?) {
        restoreKey()
    }

    /// VoiceOver のダブルタップは半角スペース（変換中は次候補）
    override func accessibilityActivate() -> Bool {
        onAction?(.space)
        return true
    }

    private func isFlick(to point: CGPoint) -> Bool {
        let dx = point.x - start.x
        return isFlickEnabled && -dx >= Self.threshold && -dx > abs(point.y - start.y)
    }

    private func showFlick(_ flicked: Bool) {
        guard flicked != (bubble != nil) else { return }
        guard flicked else {
            bubble?.removeFromSuperview()
            bubble = nil
            backgroundColor = isTracking ? .systemBlue : KeyboardView.functionKeyColor
            setTitleColor(.label, for: .normal)
            return
        }
        backgroundColor = KeyboardView.functionKeyColor
        setTitleColor(.clear, for: .normal)
        var container: UIView = self
        while let parent = container.superview, !(container is FlickPadView) { container = parent }
        let view = FlickBubbleView(character: "全角", direction: 1, key: convert(bounds, to: container),
                                   within: container.bounds, fontSize: 24)
        container.addSubview(view)
        bubble = view
    }

    private func restoreKey() {
        showFlick(false)
        backgroundColor = KeyboardView.functionKeyColor
    }
}

/// フリックした向きの 1 文字を、キーからその向きへ出す。キーの側の辺がとがった五角形
private final class FlickBubbleView: UIView {
    private static let fillColor = UIColor {
        $0.userInterfaceStyle == .dark ? UIColor(white: 0.54, alpha: 1) : .white
    }

    private let shape = CAShapeLayer()
    private let label = UILabel()

    /// `key` と `bounds` は同じ座標系。`direction` は 1: 左、2: 上、3: 右、4: 下。`bounds` からはみ出すぶんは内側へ寄せる
    init(character: String, direction: Int, key: CGRect, within bounds: CGRect, fontSize: CGFloat = 30) {
        let vertical = direction == 2 || direction == 4
        let size = vertical ? CGSize(width: key.width * 1.25, height: key.height * 1.3)
            : CGSize(width: key.width * 1.15, height: key.height + 8)
        var origin = switch direction {
        case 1: CGPoint(x: key.minX - size.width + 8, y: key.minY - 4)
        case 2: CGPoint(x: key.midX - size.width / 2, y: key.minY - size.height + 6)
        case 3: CGPoint(x: key.maxX - 8, y: key.minY - 4)
        default: CGPoint(x: key.midX - size.width / 2, y: key.maxY - 6)
        }
        origin.x = max(bounds.minX + 2, min(origin.x, bounds.maxX - size.width - 2))
        origin.y = max(bounds.minY + 2, min(origin.y, bounds.maxY - size.height - 2))
        super.init(frame: CGRect(origin: origin, size: size))
        isUserInteractionEnabled = false

        let (w, h) = (size.width, size.height)
        let tip = vertical ? h * 0.24 : w * 0.2
        // とがりを下にした形を作り、向きに合わせて写す
        let (length, breadth) = vertical ? (h, w) : (w, h)
        let corners: [(across: CGFloat, along: CGFloat, radius: CGFloat)] = [
            (0, 0, 10), (breadth, 0, 10), (breadth, length - tip, 6), (breadth / 2, length, 4),
            (0, length - tip, 6),
        ]
        shape.path = Self.roundedPolygon(corners.map { corner -> (CGFloat, CGFloat, CGFloat) in
            switch direction {
            case 1: (corner.along, corner.across, corner.radius)
            case 2: (corner.across, corner.along, corner.radius)
            case 3: (length - corner.along, corner.across, corner.radius)
            default: (corner.across, length - corner.along, corner.radius)
            }
        })
        shape.shadowPath = shape.path
        shape.shadowColor = UIColor.black.cgColor
        shape.shadowOpacity = 0.35
        shape.shadowOffset = CGSize(width: 0, height: 3)
        shape.shadowRadius = 6
        layer.addSublayer(shape)

        var body = CGRect(origin: .zero, size: size)
        switch direction {
        case 1: body.size.width -= tip
        case 2: body.size.height -= tip
        case 3: (body.origin.x, body.size.width) = (tip, w - tip)
        default: (body.origin.y, body.size.height) = (tip, h - tip)
        }
        label.frame = body
        label.text = character
        label.font = .systemFont(ofSize: fontSize)
        label.textColor = .label
        label.textAlignment = .center
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        shape.fillColor = Self.fillColor.resolvedColor(with: traitCollection).cgColor
    }

    /// 角を丸めた多角形。`corners` は頂点の x・y と丸みを順に並べる
    private static func roundedPolygon(_ corners: [(CGFloat, CGFloat, CGFloat)]) -> CGPath {
        let path = CGMutablePath()
        for (index, corner) in corners.enumerated() {
            let point = CGPoint(x: corner.0, y: corner.1)
            // 頂点から隣の頂点の方へ、丸みのぶん（辺の半分まで）離れた点
            func toward(_ other: (CGFloat, CGFloat, CGFloat)) -> CGPoint {
                let length = hypot(other.0 - point.x, other.1 - point.y)
                let ratio = length > 0 ? min(corner.2, length / 2) / length : 0
                return CGPoint(x: point.x + (other.0 - point.x) * ratio, y: point.y + (other.1 - point.y) * ratio)
            }
            let start = toward(corners[(index + corners.count - 1) % corners.count])
            if index == 0 { path.move(to: start) } else { path.addLine(to: start) }
            path.addQuadCurve(to: toward(corners[(index + 1) % corners.count]), control: point)
        }
        path.closeSubpath()
        return path
    }
}

/// 変換候補の帯と、帯を開いた一覧（`grid`。折り返して縦に送る）。候補は 1 文字ごとに 350 件ほど入れ替わるので、見えている分だけセルを作って使い回す
/// （全件のボタンを作り直すと、1 文字ごとに入力が止まる。#94）
final class CandidateBar: UICollectionView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    static let height: CGFloat = 38
    private static let rowHeight: CGFloat = 42
    var onSelect: ((Int) -> Void)?

    private var texts: [String] = []
    private var selected: Int?
    private var font = UIFont.preferredFont(forTextStyle: .body)
    private let grid: Bool
    /// 一覧で 1 行に 1 件ずつ左寄せで並べる（登録の呼び出し）
    var isOnePerRow = false
    /// 英語の予測（#357）。先頭は打ったとおりの語なので薄くし、候補の間に区切り線を引く
    var isPrediction = false

    init(grid: Bool = false) {
        self.grid = grid
        let flow = UICollectionViewFlowLayout()
        flow.scrollDirection = .horizontal
        flow.minimumLineSpacing = 2
        let rows = FilledRowsLayout(rowHeight: Self.rowHeight)
        super.init(frame: .zero, collectionViewLayout: grid ? rows : flow)
        backgroundColor = grid ? KeyboardView.keyColor : .clear
        layer.cornerRadius = grid ? 8 : 0
        showsHorizontalScrollIndicator = false
        // iOS 26 がスクロールする部品の端にかけるぼかしは、背の低い帯だと候補の文字を覆って読めなくする（#181）
        for effect in [topEdgeEffect, leftEdgeEffect, bottomEdgeEffect, rightEdgeEffect] {
            effect.isHidden = true
        }
        rows.itemWidth = { [weak self] in
            guard let self else { return 0 }
            // 一覧の幅より広い幅は、並べる側で一覧の幅に収める
            return isOnePerRow ? .greatestFiniteMagnitude : width(at: $0)
        }
        register(Cell.self, forCellWithReuseIdentifier: Cell.identifier)
        dataSource = self
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    /// `keepingPosition` は、打鍵の無いまま候補が足されたとき。見ている位置を先頭へ戻さない
    func show(_ texts: [String], selected: Int?, keepingPosition: Bool = false) {
        // 空のまま呼ばれることも多い（面の切り替え・確定のあと）
        if texts.isEmpty, self.texts.isEmpty { return }
        self.texts = texts
        self.selected = selected
        font = .preferredFont(forTextStyle: .body)
        reloadData()
        layoutIfNeeded()
        if let selected, let frame = layoutAttributesForItem(at: IndexPath(item: selected, section: 0))?.frame {
            scrollRectToVisible(frame, animated: false)
        } else if !keepingPosition {
            contentOffset = .zero
        }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        texts.count
    }

    func collectionView(_ collectionView: UICollectionView,
                        cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = dequeueReusableCell(withReuseIdentifier: Cell.identifier, for: indexPath)
        (cell as? Cell)?.show(texts[indexPath.item], font: font, selected: indexPath.item == selected, grid: grid,
                              leading: isOnePerRow)
        (cell as? Cell)?.showPrediction(isPrediction, typed: indexPath.item == 0)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        CGSize(width: width(at: indexPath.item), height: Self.height)
    }

    private func width(at index: Int) -> CGFloat {
        ceil((texts[index] as NSString).size(withAttributes: [.font: font]).width) + Cell.inset * 2
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        deselectItem(at: indexPath, animated: false)
        onSelect?(indexPath.item)
    }

    private final class Cell: UICollectionViewCell {
        static let identifier = "candidate"
        static let inset: CGFloat = 12
        private let label = UILabel()
        private let separator = UIView()
        private let divider = UIView()

        override init(frame: CGRect) {
            super.init(frame: frame)
            divider.backgroundColor = .separator
            divider.frame = CGRect(x: bounds.width - 1, y: 8, width: 1, height: bounds.height - 16)
            divider.autoresizingMask = [.flexibleLeftMargin, .flexibleHeight]
            divider.isHidden = true
            contentView.addSubview(divider)
            label.textColor = .label
            contentView.addSubview(label)
            contentView.layer.cornerRadius = 6
            separator.backgroundColor = .separator
            separator.frame = CGRect(x: 0, y: bounds.height - 0.5, width: bounds.width, height: 0.5)
            separator.autoresizingMask = [.flexibleWidth, .flexibleTopMargin]
            contentView.addSubview(separator)
            isAccessibilityElement = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

        override var isHighlighted: Bool {
            didSet { label.alpha = isHighlighted ? 0.4 : 1 }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            label.frame = contentView.bounds.insetBy(dx: Self.inset, dy: 0)
        }

        func showPrediction(_ isPrediction: Bool, typed: Bool) {
            divider.isHidden = !isPrediction
            label.textColor = isPrediction && typed ? .secondaryLabel : .label
        }

        func show(_ text: String, font: UIFont, selected: Bool, grid: Bool, leading: Bool) {
            label.textAlignment = leading ? .left : .center
            // 書き出しが同じ住所やアドレスは、末尾が見えないと見分けられない
            label.lineBreakMode = leading ? .byTruncatingMiddle : .byTruncatingTail
            label.text = text
            label.font = font
            separator.isHidden = !grid
            contentView.layer.cornerRadius = grid ? 0 : 6
            // 一覧は地がキーの色なので、選択は青みで示す
            let highlight = grid ? UIColor.systemBlue.withAlphaComponent(0.2) : KeyboardView.keyColor
            contentView.backgroundColor = selected ? highlight : .clear
            accessibilityLabel = text
            accessibilityTraits = selected ? [.button, .selected] : .button
        }
    }
}

/// 一覧の並べ方。左から詰めて折り返し、行の余りは候補に均等に配って幅を埋める（最後の行は配らない）
private final class FilledRowsLayout: UICollectionViewLayout {
    var itemWidth: (Int) -> CGFloat = { _ in 0 }
    private let rowHeight: CGFloat
    private var attributes: [UICollectionViewLayoutAttributes] = []
    private var size = CGSize.zero

    init(rowHeight: CGFloat) {
        self.rowHeight = rowHeight
        super.init()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func prepare() {
        attributes = []
        size = .zero
        guard let collectionView, collectionView.bounds.width > 0 else { return }
        let width = collectionView.bounds.width
        var row: [CGFloat] = []
        var used: CGFloat = 0
        var y: CGFloat = 0
        func place(filling: Bool) {
            let extra = filling ? (width - used) / CGFloat(row.count) : 0
            var x: CGFloat = 0
            for itemWidth in row {
                let item = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: attributes.count, section: 0))
                item.frame = CGRect(x: x, y: y, width: itemWidth + extra, height: rowHeight)
                attributes.append(item)
                x = item.frame.maxX
            }
            y += rowHeight
            row = []
            used = 0
        }
        for index in 0..<collectionView.numberOfItems(inSection: 0) {
            // 一覧より長い候補は、一覧の幅に収めて省略表示にする
            let next = min(itemWidth(index), width)
            if !row.isEmpty, used + next > width { place(filling: true) }
            row.append(next)
            used += next
        }
        if !row.isEmpty { place(filling: false) }
        size = CGSize(width: width, height: y)
    }

    override var collectionViewContentSize: CGSize { size }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        attributes.filter { $0.frame.intersects(rect) }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        attributes.indices.contains(indexPath.item) ? attributes[indexPath.item] : nil
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        newBounds.width != size.width
    }
}

/// フリックの面（かな、または数字・記号）。上から入力中の読み、変換候補の帯、5 列 × 4 段のキー
final class FlickPadView: UIView {
    enum Kind { case kana, number }

    /// 帯とキー、キーどうしのすき間
    private static let spacing: CGFloat = 6

    var onAction: ((KeyAction) -> Void)?
    var onSelectCandidate: ((Int) -> Void)?
    let globeButton = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)

    private let kind: Kind
    private let candidateBar = CandidateBar()
    /// 打ったままの読み。下線の文字は変換後の表記になるので、打ち間違いはここで確かめる（#267）。
    /// 打ち始めにキーが動かないように、空でも場所を取っておく
    private let readingLabel = UILabel()
    /// 帯を開いた一覧。右の列（削除・次候補・確定）を残して、ほかの場所に重ねる
    private let candidateGrid = CandidateBar(grid: true)
    private let openButton = UIButton(type: .system)
    /// 打っていないときに、一覧を開くボタンの場所へ出す「キーボードを隠す」（#368）
    let hideButton = KeyboardView.makeHideButton()
    private let closeButton = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)
    /// 一覧を開いている間は隠すビュー
    private var coveredViews: [UIView] = []
    /// 候補の帯に重ねる「選んだ文に声で指示」
    let editButton = KeyboardView.makeEditStrip()
    private var candidates: (texts: [String], selected: Int?) = ([], nil)
    private var isExpanded = false
    /// 一覧に出している登録。nil なら変換候補の一覧
    private var recallTexts: [String]?
    private var isComposing = false
    private let spaceButton = SpaceKey(type: .system)
    private let returnButton = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)
    private let deleteKey = DeleteKey()
    private var modifyButton: UIButton?
    private weak var activeKey: FlickButton?
    /// 5 列 × 4 段のキー。候補の帯は含まない
    private var keyGrid: UIView?
    private var hitArea: KeyHitArea?

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    func showCandidates(_ texts: [String], selected: Int?, reading: String, keepingPosition: Bool = false) {
        let composing = !reading.isEmpty
        // 面の切り替えなどのアニメーションの中で呼ばれても、文字を重ねたり薄くしたりせずに差し替える
        UIView.performWithoutAnimation {
            readingLabel.text = reading
            readingLabel.isAccessibilityElement = composing
            readingLabel.accessibilityLabel = "読み、\(reading)"
            candidates = (texts, selected)
            isComposing = composing
            candidateBar.show(texts, selected: selected, keepingPosition: keepingPosition)
            openButton.isHidden = texts.isEmpty
            // 登録の一覧を開いている間は、帯ごと透明になる
            hideButton.isHidden = composing || !texts.isEmpty
            if recallTexts != nil {
                // 登録の一覧は変換候補の更新で閉じたり差し替えたりしない。打ち始めたら閉じる
                if composing { setExpanded(false) }
            } else if texts.isEmpty {
                setExpanded(false)
            } else if isExpanded {
                candidateGrid.show(texts, selected: selected, keepingPosition: keepingPosition)
            }
            spaceButton.setTitle(composing ? "次候補" : "空白", for: .normal)
            spaceButton.isFlickEnabled = !composing
            returnButton.setTitle(composing ? "確定" : "改行", for: .normal)
            returnButton.backgroundColor = composing ? .systemBlue : KeyboardView.functionKeyColor
            returnButton.setTitleColor(composing ? .white : .label, for: .normal)
            modifyButton?.setTitle(composing ? "小゛゜" : nil, for: .normal)
            modifyButton?.setImage(composing ? nil : UIImage(systemName: "person.text.rectangle"), for: .normal)
            modifyButton?.accessibilityLabel = composing ? "小書き・濁点" : "登録を呼び出す"
            [spaceButton, returnButton, modifyButton].forEach { $0?.layoutIfNeeded() }
        }
    }

    /// 角にあって押しにくいキーの、反応する範囲を広げる（#202・#235）。
    /// 一覧を開く・閉じるボタンは、上端と右端の余白、左の候補の端、下の削除キーの上の端まで。
    /// 削除キーは右端の余白まで。上の端は、一覧のボタンが出ている間だけ譲る。
    /// ほかのキーのすき間と余白は、いちばん近いキーが受ける（#352）
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled, alpha > 0.01, bounds.contains(point) else {
            return super.hitTest(point, with: event)
        }
        let button = isExpanded ? closeButton : openButton
        let deleteFrame = deleteKey.convert(deleteKey.bounds, to: self)
        if !button.isHidden {
            let left = button.convert(button.bounds, to: self).minX - 12
            if point.x >= left, point.y < deleteFrame.minY + 6 { return button }
        }
        if point.x >= deleteFrame.minX, point.y >= deleteFrame.minY, point.y < deleteFrame.maxY { return deleteKey }
        let hit = super.hitTest(point, with: event)
        guard let hitArea, let keyGrid,
              point.y >= keyGrid.convert(keyGrid.bounds, to: self).minY - Self.spacing else { return hit }
        return hitArea.resolve(point, in: self, hit: hit)
    }

    /// 登録の呼び出しの一覧を開いていれば閉じる
    func closeRecall() {
        if recallTexts != nil { setExpanded(false) }
    }

    /// 打っている途中は「小゛゜」、それ以外は登録の一覧を開く
    private func modifyTapped() {
        // 指を置いたままのかなを先に入れて、打っている途中かを確定させる
        activeKey?.commit()
        guard !isComposing else { return send(.modify) }
        setExpanded(true, recalling: WordDictionary.recallTexts())
    }

    private func setExpanded(_ expanded: Bool, recalling: [String]? = nil) {
        guard expanded != isExpanded else { return }
        isExpanded = expanded
        recallTexts = expanded ? recalling : nil
        closeButton.accessibilityLabel = recalling == nil ? "候補の一覧を閉じる" : "登録の一覧を閉じる"
        UIView.performWithoutAnimation {
            // isHidden だと並びが詰まるので、透明にする（透明なビューはタッチも VoiceOver も受けない）
            coveredViews.forEach { $0.alpha = expanded ? 0 : 1 }
            candidateGrid.isHidden = !expanded
            closeButton.isHidden = !expanded
            candidateGrid.isOnePerRow = recallTexts != nil
            candidateGrid.backgroundView = recallTexts?.isEmpty == true ? Self.emptyRecallLabel() : nil
            if expanded {
                // 折り返しの幅が決まってから並べる
                layoutIfNeeded()
                candidateGrid.show(recallTexts ?? candidates.texts,
                                   selected: recallTexts == nil ? candidates.selected : nil)
            } else {
                candidateGrid.show([], selected: nil)
            }
        }
        UIAccessibility.post(notification: .layoutChanged, argument: expanded ? candidateGrid : openButton)
    }

    private static func emptyRecallLabel() -> UILabel {
        let label = UILabel()
        label.text = "まだ登録がありません。\nkakitori アプリの「単語帳」で登録すると、ここから入れられます。"
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.numberOfLines = 0
        return label
    }

    private func build() {
        readingLabel.font = .systemFont(ofSize: 13)
        readingLabel.textColor = .secondaryLabel
        // 長い読みは先頭を省き、打ったばかりの文字を見せる
        readingLabel.lineBreakMode = .byTruncatingHead
        readingLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(readingLabel)
        let bar = UIView()
        candidateBar.onSelect = { [weak self] in self?.onSelectCandidate?($0) }
        candidateGrid.onSelect = { [weak self] index in
            guard let self else { return }
            let recalled = recallTexts?[index]
            setExpanded(false)
            if let recalled { send(.recall(recalled)) } else { onSelectCandidate?(index) }
        }
        openButton.setImage(UIImage(systemName: "chevron.down"), for: .normal)
        openButton.tintColor = .label
        openButton.accessibilityLabel = "候補の一覧を開く"
        closeButton.setImage(UIImage(systemName: "chevron.up"), for: .normal)
        closeButton.accessibilityLabel = "候補の一覧を閉じる"
        for (button, expanded) in [(openButton, true), (closeButton, false)] {
            let toggle = { [weak self] in
                // 指を置いたままのキーを先に入れて、候補を最新にする
                self?.activeKey?.commit()
                self?.setExpanded(expanded && self?.candidates.texts.isEmpty == false)
            }
            // 指を離すのを待たずに開閉する。短く触れても、指がずれても反応させる（#235）
            button.addAction(UIAction { _ in toggle() }, for: .touchDown)
            button.accessibilityActivateBlock = {
                toggle()
                return true
            }
        }
        let separator = UIView()
        separator.backgroundColor = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        openButton.addSubview(separator)
        for view in [candidateBar, openButton, hideButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(view)
        }

        let keys: [[FlickKey]] = switch kind {
        case .kana: FlickKey.kana
        case .number: FlickKey.number
        }
        let columns = keys.map { $0.map(makeFlickButton) }

        let voice = functionKey(" 声") { .switchFace(.voice) }
        voice.setImage(UIImage(systemName: "mic.fill"), for: .normal)
        voice.accessibilityLabel = "声の入力"
        let other = kind == .kana
            ? functionKey("123") { .switchFace(.number) }
            : functionKey("かな") { .switchFace(.kana) }
        let abc = functionKey("ABC") { .switchFace(.alphabet) }
        globeButton.setImage(UIImage(systemName: "globe"), for: .normal)
        globeButton.accessibilityLabel = "次のキーボード"
        let left = cursorKey("◀", offset: -1)
        left.accessibilityLabel = "カーソルを左へ"
        let right = cursorKey("▶", offset: 1)
        right.accessibilityLabel = "カーソルを右へ"
        let cursorRow = row([globeButton, left, right])
        cursorRow.spacing = 3

        deleteKey.onAction = { [weak self] in self?.send($0) }
        KeyboardView.styleKey(spaceButton, color: KeyboardView.functionKeyColor)
        spaceButton.setTitle("空白", for: .normal)
        // 指を置いたままのかなを先に入れて、変換中かどうかを確定させる
        spaceButton.onBegin = { [weak self] in self?.activeKey?.commit() }
        spaceButton.onAction = { [weak self] in self?.send($0) }
        returnButton.setTitle("改行", for: .normal)
        returnButton.addAction(UIAction { [weak self] _ in self?.send(.enter) }, for: .touchUpInside)

        // 左列・かな 3 列・右列。4 段目は左から「小゛゜」か空き、わ、、。?!
        var middle = columns
        if kind == .kana {
            let modify = KeyboardView.makeKey(color: KeyboardView.keyColor)
            modify.addAction(UIAction { [weak self] _ in self?.modifyTapped() }, for: .touchUpInside)
            modifyButton = modify
            middle[0].append(modify)
        }
        let leftColumn = column([voice, other, abc, cursorRow])
        let middleColumns = middle.map { column($0) }
        let rightColumn = UIStackView(arrangedSubviews: [deleteKey, spaceButton, returnButton])
        rightColumn.axis = .vertical
        rightColumn.spacing = Self.spacing

        let grid = row([leftColumn] + middleColumns + [rightColumn])
        let stack = UIStackView(arrangedSubviews: [bar, grid])
        stack.axis = .vertical
        stack.spacing = Self.spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        coveredViews = [bar, leftColumn] + middleColumns
        editButton.addAction(UIAction { [weak self] _ in self?.send(.editSelection) }, for: .touchUpInside)
        addSubview(editButton)
        for view in [candidateGrid, closeButton] {
            view.isHidden = true
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            candidateGrid.topAnchor.constraint(equalTo: stack.topAnchor),
            candidateGrid.bottomAnchor.constraint(equalTo: stack.bottomAnchor),
            candidateGrid.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            candidateGrid.trailingAnchor.constraint(equalTo: rightColumn.leadingAnchor, constant: -6),
            closeButton.topAnchor.constraint(equalTo: bar.topAnchor),
            closeButton.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            closeButton.leadingAnchor.constraint(equalTo: rightColumn.leadingAnchor),
            closeButton.trailingAnchor.constraint(equalTo: rightColumn.trailingAnchor),

            editButton.topAnchor.constraint(equalTo: bar.topAnchor),
            editButton.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            editButton.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            editButton.trailingAnchor.constraint(equalTo: hideButton.leadingAnchor),

            hideButton.topAnchor.constraint(equalTo: bar.topAnchor),
            hideButton.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            hideButton.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            hideButton.widthAnchor.constraint(equalTo: rightColumn.widthAnchor),

            openButton.topAnchor.constraint(equalTo: bar.topAnchor),
            openButton.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            openButton.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            // 閉じるボタンと同じ幅にして、押せる範囲を広げる（#202）
            openButton.widthAnchor.constraint(equalTo: rightColumn.widthAnchor),
            separator.leadingAnchor.constraint(equalTo: openButton.leadingAnchor),
            separator.centerYAnchor.constraint(equalTo: openButton.centerYAnchor),
            separator.widthAnchor.constraint(equalToConstant: 1),
            separator.heightAnchor.constraint(equalToConstant: 24),

            readingLabel.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            readingLabel.heightAnchor.constraint(equalToConstant: 16),
            readingLabel.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 12),
            readingLabel.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -12),

            stack.topAnchor.constraint(equalTo: readingLabel.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            bar.heightAnchor.constraint(equalToConstant: CandidateBar.height),
            deleteKey.heightAnchor.constraint(equalTo: spaceButton.heightAnchor),
            returnButton.heightAnchor.constraint(equalTo: deleteKey.heightAnchor, multiplier: 2, constant: 6),

            candidateBar.topAnchor.constraint(equalTo: bar.topAnchor),
            candidateBar.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            candidateBar.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            candidateBar.trailingAnchor.constraint(equalTo: openButton.leadingAnchor),
        ])
        KeyFeedback.attach(in: self)
        backgroundColor = KeyHitArea.backgroundColor
        keyGrid = grid
        hitArea = KeyHitArea(container: grid, limit: 12)
        showCandidates([], selected: nil, reading: "")
    }

    private func cursorKey(_ title: String, offset: Int) -> UIButton {
        let button = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 15)
        button.addAction(UIAction { [weak self] _ in self?.send(.cursorDown(offset)) }, for: .touchDown)
        button.addAction(UIAction { [weak self] _ in self?.send(.cursorUp) },
                         for: [.touchUpInside, .touchUpOutside, .touchCancel])
        return button
    }

    private func makeFlickButton(_ key: FlickKey) -> UIView {
        // 数字の無いキー（()[] と .,-/）は、表示の並びがそのまま入る記号を表す
        let button = FlickButton(key: key, showsHint: kind == .number && key.title.count == 1)
        button.onBegin = { [weak self, weak button] in
            if self?.activeKey !== button { self?.activeKey?.commit() }
            self?.activeKey = button
        }
        button.onCommit = { [weak self] direction in self?.commit(key, direction: direction) }
        return button
    }

    /// 同じキーを続けて打っても、毎回そのまま入れる（連打で文字を切り替えない。#115）
    private func commit(_ key: FlickKey, direction: Int) {
        let character = key.characters[direction]
        onAction?(kind == .number ? .text(character) : .kana(character))
    }

    private func send(_ action: KeyAction) {
        activeKey?.commit()
        // 「確定」は読みが残っても一覧を閉じる
        if case .enter = action { setExpanded(false) }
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
        stack.spacing = Self.spacing
        stack.distribution = .fillEqually
        return stack
    }

    private func row(_ views: [UIView]) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.spacing = Self.spacing
        stack.distribution = .fillEqually
        return stack
    }
}
