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

    /// 記号の面にタップ用で並べる文字
    static let symbols = ("@#$%&*+−=/\\|_~^:;!?.,'\"`()[]{}<>¥€£、。・…「」『』【】（）！？〜※〒○×△□☆★♪→←↑↓")
        .map(String.init)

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
    private var start = CGPoint.zero
    private var direction = 0
    private var isActive = false
    private var guide: FlickGuideView?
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
        showGuides()
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard isActive else { return false }
        direction = direction(to: touch.location(in: self))
        guide?.select(direction)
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
        let view = FlickGuideView(characters: key.characters, keyFrame: convert(bounds, to: container))
        container.addSubview(view)
        view.select(direction)
        guide = view
    }

    private func hideGuides() {
        guide?.removeFromSuperview()
        guide = nil
    }
}

/// 指を置いている間の候補。キーの上に重ねる、輪郭の付いたひとつながりの十字で、選んでいる方向は中央へとがる五角形で示す
private final class FlickGuideView: UIView {
    private static let fillColor = UIColor {
        $0.userInterfaceStyle == .dark ? UIColor(white: 0.17, alpha: 1) : .white
    }
    private static let lineColor = UIColor {
        $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.45) : UIColor(white: 0, alpha: 0.18)
    }

    private let characters: [String]
    private let keySize: CGSize
    private let cross = CAShapeLayer()
    private let highlight = CAShapeLayer()
    private var labels: [UILabel] = []
    private var direction = 0

    /// 十字の中心から端まで
    private var reach: CGSize { CGSize(width: keySize.width * 1.3, height: keySize.height * 1.46) }
    /// 縦の腕の幅の半分と、横の腕の高さの半分
    private var arm: CGSize { CGSize(width: keySize.width * 0.41, height: keySize.height / 2) }
    private var middle: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }

    init(characters: [String], keyFrame: CGRect) {
        self.characters = characters
        keySize = keyFrame.size
        super.init(frame: .zero)
        frame = CGRect(x: keyFrame.midX - reach.width, y: keyFrame.midY - reach.height,
                       width: reach.width * 2, height: reach.height * 2)
        isUserInteractionEnabled = false
        cross.lineWidth = 1
        cross.shadowColor = UIColor.black.cgColor
        cross.shadowOffset = CGSize(width: 0, height: 4)
        cross.shadowRadius = 6
        layer.addSublayer(cross)
        layer.addSublayer(highlight)
        let dx = keySize.width * 0.87
        let dy = keySize.height * 0.93
        let offsets = [CGPoint.zero, CGPoint(x: -dx, y: 0), CGPoint(x: 0, y: -dy),
                       CGPoint(x: dx, y: 0), CGPoint(x: 0, y: dy)]
        labels = zip(characters, offsets).map { character, offset in
            let label = UILabel(frame: CGRect(origin: .zero, size: keySize))
            label.center = CGPoint(x: middle.x + offset.x, y: middle.y + offset.y)
            label.text = character
            label.font = .systemFont(ofSize: 22, weight: .medium)
            label.textAlignment = .center
            addSubview(label)
            return label
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    /// 0: 中央、1: 左、2: 上、3: 右、4: 下。文字の無い方向は、入る文字と同じ中央を示す
    func select(_ direction: Int) {
        self.direction = characters.indices.contains(direction) ? direction : 0
        update()
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        update()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        update()
    }

    private func update() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let outline = crossPath()
        cross.path = outline
        cross.shadowPath = outline
        cross.shadowOpacity = traitCollection.userInterfaceStyle == .dark ? 0.6 : 0.22
        cross.fillColor = Self.fillColor.resolvedColor(with: traitCollection).cgColor
        cross.strokeColor = Self.lineColor.resolvedColor(with: traitCollection).cgColor
        highlight.path = highlightPath()
        highlight.fillColor = UIColor.systemBlue.resolvedColor(with: traitCollection).cgColor
        CATransaction.commit()
        for (index, label) in labels.enumerated() {
            label.textColor = index == direction ? .white : .label
        }
    }

    private func crossPath() -> CGPath {
        let (x, y) = (middle.x, middle.y)
        let (a, b, w, h) = (arm.width, arm.height, reach.width, reach.height)
        var corners: [(CGFloat, CGFloat, CGFloat)] = [
            (x - a, y - h, 16), (x + a, y - h, 16), (x + a, y - b, 10), (x + w, y - b, 16), (x + w, y + b, 16),
        ]
        // 下の文字が無いキー（「()[]」など）は、下の腕を出さない
        if characters.count > 4 {
            corners += [(x + a, y + b, 10), (x + a, y + h, 16), (x - a, y + h, 16), (x - a, y + b, 10)]
        }
        corners += [(x - w, y + b, 16), (x - w, y - b, 16), (x - a, y - b, 10)]
        return Self.roundedPolygon(corners)
    }

    private func highlightPath() -> CGPath {
        if direction == 0 {
            let size = CGSize(width: keySize.width - 19, height: keySize.height - 6)
            let rect = CGRect(x: middle.x - size.width / 2, y: middle.y - size.height / 2,
                              width: size.width, height: size.height)
            return UIBezierPath(roundedRect: rect, cornerRadius: 12).cgPath
        }
        let vertical = direction == 2 || direction == 4
        let sign: CGFloat = direction == 1 || direction == 2 ? -1 : 1
        let half = (vertical ? arm.width : arm.height) - 4
        let near = vertical ? arm.height - 6 : arm.width - 4
        let far = (vertical ? reach.height : reach.width) - 4
        let tip: CGFloat = 9
        // along は中央から選んだ方向へ、across はそれと直角の向き
        func corner(_ along: CGFloat, _ across: CGFloat, _ radius: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
            vertical ? (middle.x + across, middle.y + sign * along, radius)
                : (middle.x + sign * along, middle.y + across, radius)
        }
        return Self.roundedPolygon([
            corner(near, 0, 3), corner(near + tip, half, 5), corner(far, half, 12),
            corner(far, -half, 12), corner(near + tip, -half, 5),
        ])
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
    /// 一覧の 1 段に並べる数。nil なら文字の幅で詰める
    var columns: Int?

    private var texts: [String] = []
    private var selected: Int?
    private var font = UIFont.preferredFont(forTextStyle: .body)
    private let grid: Bool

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
        rows.itemWidth = { [weak self] in self?.width(at: $0) ?? 0 }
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
        (cell as? Cell)?.show(texts[indexPath.item], font: font, selected: indexPath.item == selected, grid: grid)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        CGSize(width: width(at: indexPath.item), height: Self.height)
    }

    private func width(at index: Int) -> CGFloat {
        if let columns { return floor(bounds.width / CGFloat(columns)) }
        return ceil((texts[index] as NSString).size(withAttributes: [.font: font]).width) + Cell.inset * 2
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

        override init(frame: CGRect) {
            super.init(frame: frame)
            label.textColor = .label
            label.textAlignment = .center
            label.frame = contentView.bounds
            label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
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

        func show(_ text: String, font: UIFont, selected: Bool, grid: Bool) {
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

/// フリックの面（かな、または数字・記号）と記号の面。上が変換候補の帯、下が 5 列 × 4 段のキー。
/// 記号の面は、中の 3 列の代わりに、タップで入れる記号の一覧を出す
final class FlickPadView: UIView {
    enum Kind { case kana, number, symbol }

    var onAction: ((KeyAction) -> Void)?
    var onSelectCandidate: ((Int) -> Void)?
    let globeButton = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)

    private let kind: Kind
    private let candidateBar = CandidateBar()
    /// 帯を開いた一覧。右の列（削除・次候補・確定）を残して、ほかの場所に重ねる
    private let candidateGrid = CandidateBar(grid: true)
    private let openButton = UIButton(type: .system)
    private let closeButton = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)
    /// 一覧を開いている間は隠すビュー
    private var coveredViews: [UIView] = []
    private var candidates: (texts: [String], selected: Int?) = ([], nil)
    private var isExpanded = false
    private let spaceButton = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)
    private let returnButton = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)
    private var modifyButton: UIButton?
    private weak var activeKey: FlickButton?

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    func showCandidates(_ texts: [String], selected: Int?, composing: Bool) {
        // 面の切り替えなどのアニメーションの中で呼ばれても、文字を重ねたり薄くしたりせずに差し替える
        UIView.performWithoutAnimation {
            candidates = (texts, selected)
            candidateBar.show(texts, selected: selected)
            openButton.isHidden = texts.isEmpty
            if texts.isEmpty {
                setExpanded(false)
            } else if isExpanded {
                candidateGrid.show(texts, selected: selected)
            }
            spaceButton.setTitle(composing ? "次候補" : "空白", for: .normal)
            returnButton.setTitle(composing ? "確定" : "改行", for: .normal)
            returnButton.backgroundColor = composing ? .systemBlue : KeyboardView.functionKeyColor
            returnButton.setTitleColor(composing ? .white : .label, for: .normal)
            modifyButton?.setTitle(composing ? "小゛゜" : "^_^", for: .normal)
            [spaceButton, returnButton, modifyButton].forEach { $0?.layoutIfNeeded() }
        }
    }

    private func setExpanded(_ expanded: Bool) {
        guard expanded != isExpanded else { return }
        isExpanded = expanded
        UIView.performWithoutAnimation {
            // isHidden だと並びが詰まるので、透明にする（透明なビューはタッチも VoiceOver も受けない）
            coveredViews.forEach { $0.alpha = expanded ? 0 : 1 }
            candidateGrid.isHidden = !expanded
            closeButton.isHidden = !expanded
            if expanded {
                // 折り返しの幅が決まってから並べる
                layoutIfNeeded()
                candidateGrid.show(candidates.texts, selected: candidates.selected)
            } else {
                candidateGrid.show([], selected: nil)
            }
        }
        UIAccessibility.post(notification: .layoutChanged, argument: expanded ? candidateGrid : openButton)
    }

    private func build() {
        let bar = UIView()
        candidateBar.onSelect = { [weak self] in self?.onSelectCandidate?($0) }
        candidateGrid.onSelect = { [weak self] index in
            self?.setExpanded(false)
            self?.onSelectCandidate?(index)
        }
        openButton.setImage(UIImage(systemName: "chevron.down"), for: .normal)
        openButton.tintColor = .label
        openButton.accessibilityLabel = "候補の一覧を開く"
        closeButton.setImage(UIImage(systemName: "chevron.up"), for: .normal)
        closeButton.accessibilityLabel = "候補の一覧を閉じる"
        for (button, expanded) in [(openButton, true), (closeButton, false)] {
            button.addAction(UIAction { [weak self] _ in
                // 指を置いたままのキーを先に入れて、候補を最新にする
                self?.activeKey?.commit()
                self?.setExpanded(expanded && self?.candidates.texts.isEmpty == false)
            }, for: .touchUpInside)
        }
        let separator = UIView()
        separator.backgroundColor = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        openButton.addSubview(separator)
        for view in [candidateBar, openButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(view)
        }

        let keys: [[FlickKey]] = switch kind {
        case .kana: FlickKey.kana
        case .number: FlickKey.number
        case .symbol: []
        }
        let columns = keys.map { $0.map(makeFlickButton) }

        let voice = functionKey(" 声") { .switchFace(.voice) }
        voice.setImage(UIImage(systemName: "mic.fill"), for: .normal)
        voice.accessibilityLabel = "声の入力"
        // かな・数字の面は、2 段目を半分ずつにして記号の面への切り替えを置く
        let first: UIView
        if kind == .symbol {
            first = functionKey("かな") { .switchFace(.kana) }
        } else {
            let other = kind == .kana
                ? functionKey("123") { .switchFace(.number) }
                : functionKey("かな") { .switchFace(.kana) }
            let symbol = functionKey("記号") { .switchFace(.symbol) }
            for button in [other, symbol] { button.titleLabel?.font = .systemFont(ofSize: 13) }
            let pair = row([other, symbol])
            pair.spacing = 3
            first = pair
        }
        let abc = functionKey("ABC") { .switchFace(.alphabet) }
        globeButton.setImage(UIImage(systemName: "globe"), for: .normal)
        globeButton.accessibilityLabel = "次のキーボード"
        let left = cursorKey("◀", offset: -1)
        left.accessibilityLabel = "カーソルを左へ"
        let right = cursorKey("▶", offset: 1)
        right.accessibilityLabel = "カーソルを右へ"
        let cursorRow = row([globeButton, left, right])
        cursorRow.spacing = 3

        let delete = DeleteKey()
        delete.onAction = { [weak self] in self?.send($0) }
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
        let symbolArea = UIView()
        let middleColumns = kind == .symbol ? [symbolArea] : middle.map { column($0) }
        let rightColumn = UIStackView(arrangedSubviews: [delete, spaceButton, returnButton])
        rightColumn.axis = .vertical
        rightColumn.spacing = 6

        let grid = row([leftColumn] + middleColumns + [rightColumn])
        if kind == .symbol { grid.distribution = .fill }
        let stack = UIStackView(arrangedSubviews: [bar, grid])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        coveredViews = [bar, leftColumn] + middleColumns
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

            openButton.topAnchor.constraint(equalTo: bar.topAnchor),
            openButton.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            openButton.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            openButton.widthAnchor.constraint(equalToConstant: 44),
            separator.leadingAnchor.constraint(equalTo: openButton.leadingAnchor),
            separator.centerYAnchor.constraint(equalTo: openButton.centerYAnchor),
            separator.widthAnchor.constraint(equalToConstant: 1),
            separator.heightAnchor.constraint(equalToConstant: 24),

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
            candidateBar.trailingAnchor.constraint(equalTo: openButton.leadingAnchor),
        ])
        if kind == .symbol { buildSymbolList(in: symbolArea, stack: stack, sideColumns: (leftColumn, rightColumn)) }
        showCandidates([], selected: nil, composing: false)
    }

    /// 記号の一覧を、帯の高さも使って中の 3 列の場所に重ねる
    private func buildSymbolList(in area: UIView, stack: UIView, sideColumns: (left: UIView, right: UIView)) {
        let list = CandidateBar(grid: true)
        list.columns = 5
        list.onSelect = { [weak self] in self?.send(.text(FlickKey.symbols[$0])) }
        list.translatesAutoresizingMaskIntoConstraints = false
        addSubview(list)
        NSLayoutConstraint.activate([
            // ほかの面とキーの幅を揃える（中の 3 列ぶん＝左の列 3 つと隙間 2 つ）
            area.widthAnchor.constraint(equalTo: sideColumns.left.widthAnchor, multiplier: 3, constant: 12),
            sideColumns.right.widthAnchor.constraint(equalTo: sideColumns.left.widthAnchor),
            list.topAnchor.constraint(equalTo: stack.topAnchor),
            list.bottomAnchor.constraint(equalTo: stack.bottomAnchor),
            list.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: area.trailingAnchor),
        ])
        list.show(FlickKey.symbols, selected: nil)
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
        let button = FlickButton(key: key)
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
