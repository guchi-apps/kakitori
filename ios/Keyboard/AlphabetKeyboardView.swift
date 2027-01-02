import UIKit

/// 英字 QWERTY の面と、同じ配列の数字・記号の面。英字の面は上の空きに予測を出す（#357）。自動修正はしない
final class AlphabetKeyboardView: UIView {
    enum Kind { case letters, number }
    private enum Shift { case off, once, locked }

    /// 数字・記号の 2 ページ。上・中・下の段の順
    private static let numberPages = [
        ["1234567890", "-/:;()¥&@\"", ".,?!'"],
        ["[]{}#%^*+=", "_\\|~<>$€£•", ".,?!'"],
    ]

    var onAction: ((KeyAction) -> Void)?
    let globeButton = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)

    /// 上の空きに出す「選んだ文に声で指示」
    let editButton = KeyboardView.makeEditStrip()

    /// 上の空きの右端の「キーボードを隠す」。予測が出ている間は隠す（#368）
    let hideButton = KeyboardView.makeHideButton()

    /// 予測の帯で押した語。`typed` はその帯を作ったときの打ちかけの語
    var onSelectPrediction: ((_ prediction: String, _ typed: String) -> Void)?
    private let predictionBar = CandidateBar()
    private var predictions: (typed: String, words: [String]) = ("", [])

    private static let popupColor = UIColor {
        $0.userInterfaceStyle == .dark ? UIColor(white: 0.54, alpha: 1) : .white
    }

    private var shift = Shift.off
    private var shiftTappedAt: Date?
    private var characterButtons: [UIButton] = []
    /// 下の段の左のキー。英字はシフト、数字・記号はページの切り替え
    private let shiftButton = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)
    private var page = 0
    private let kind: Kind
    /// 押しているキーの上に出す拡大表示
    private var popups: [ObjectIdentifier: UIView] = [:]
    private var keyGrid: UIView?
    private var hitArea: KeyHitArea?

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        build()
    }

    func showFirstPage() {
        page = 0
        applyPage()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    /// 打ったとおりの語を左端に、続けて予測を出す。`typed` が空なら帯を空にする
    func showPredictions(_ words: [String], typed: String) {
        predictions = (typed, words)
        hideButton.isHidden = !typed.isEmpty
        UIView.performWithoutAnimation {
            predictionBar.show(typed.isEmpty ? [] : ["“\(typed)”"] + words, selected: nil)
        }
    }

    /// キーのすき間と余白は、いちばん近いキーが受ける。上の空きは除く（#352）
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard !isHidden, isUserInteractionEnabled, alpha > 0.01, bounds.contains(point), let hitArea, let keyGrid,
              point.y >= keyGrid.convert(keyGrid.bounds, to: self).minY - 6 else { return hit }
        return hitArea.resolve(point, in: self, hit: hit)
    }

    private func build() {
        let rows = kind == .letters ? ["qwertyuiop", "asdfghjkl", "zxcvbnm"] : Self.numberPages[0]
        let top = row(rows[0].map(characterKey))
        top.distribution = .fillEqually
        let middle = row(rows[1].map(characterKey))
        middle.distribution = .fillEqually
        // 英字の中の段は 9 個なので、左右を空ける
        if kind == .letters {
            middle.isLayoutMarginsRelativeArrangement = true
            middle.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 18)
        }

        shiftButton.addAction(UIAction { [weak self] _ in self?.shiftTapped() }, for: .touchUpInside)
        let delete = DeleteKey()
        delete.onAction = { [weak self] in self?.onAction?($0) }
        let keys = rows[2].map(characterKey)
        let bottomKeys = row([shiftButton] + keys + [delete])
        bottomKeys.distribution = .fill

        let other = kind == .letters
            ? functionKey("123", .switchFace(.alphabetNumber))
            : functionKey("ABC", .switchFace(.alphabet))
        let kana = functionKey("かな", .switchFace(.kana))
        let voice = functionKey("", .switchFace(.voice))
        voice.setImage(UIImage(systemName: "mic.fill"), for: .normal)
        voice.accessibilityLabel = "声の入力"
        globeButton.setImage(UIImage(systemName: "globe"), for: .normal)
        globeButton.accessibilityLabel = "次のキーボード"
        let space = KeyboardView.makeKey(color: KeyboardView.keyColor)
        space.setTitle("space", for: .normal)
        space.addAction(UIAction { [weak self] _ in self?.onAction?(.space) }, for: .touchUpInside)
        let enter = functionKey("改行", .enter)
        let bottom = row([globeButton, kana, other, voice, space, enter])
        bottom.distribution = .fill

        let stack = UIStackView(arrangedSubviews: [top, middle, bottomKeys, bottom])
        stack.axis = .vertical
        stack.spacing = 8
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        if kind == .letters {
            predictionBar.isPrediction = true
            predictionBar.onSelect = { [weak self] index in
                guard let self, index <= predictions.words.count else { return }
                let word = index == 0 ? predictions.typed : predictions.words[index - 1]
                onSelectPrediction?(word, predictions.typed)
            }
            predictionBar.translatesAutoresizingMaskIntoConstraints = false
            addSubview(predictionBar)
            NSLayoutConstraint.activate([
                predictionBar.topAnchor.constraint(equalTo: topAnchor, constant: 6),
                predictionBar.heightAnchor.constraint(equalToConstant: CandidateBar.height),
                predictionBar.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
                predictionBar.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            ])
        }
        editButton.addAction(UIAction { [weak self] _ in self?.onAction?(.editSelection) }, for: .touchUpInside)
        addSubview(editButton)
        addSubview(hideButton)

        var constraints = [
            editButton.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            editButton.heightAnchor.constraint(equalToConstant: 38),
            editButton.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            editButton.trailingAnchor.constraint(equalTo: hideButton.leadingAnchor),
            hideButton.topAnchor.constraint(equalTo: editButton.topAnchor),
            hideButton.heightAnchor.constraint(equalTo: editButton.heightAnchor),
            hideButton.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            hideButton.widthAnchor.constraint(equalToConstant: 60),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 50),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            shiftButton.widthAnchor.constraint(equalTo: delete.widthAnchor),
            enter.widthAnchor.constraint(equalToConstant: 76),
        ]
        constraints += keys.dropFirst().map { $0.widthAnchor.constraint(equalTo: keys[0].widthAnchor) }
        // 数字・記号の下の段はキーが少ないので、切り替えと削除の幅を決めて、残りを文字で分ける
        constraints.append(kind == .letters
            ? shiftButton.widthAnchor.constraint(equalTo: keys[0].widthAnchor, multiplier: 1.4)
            : shiftButton.widthAnchor.constraint(equalToConstant: 48))
        constraints += [globeButton, other, kana, voice].map { $0.widthAnchor.constraint(equalToConstant: 42) }
        NSLayoutConstraint.activate(constraints)
        if kind == .letters {
            shiftButton.accessibilityLabel = "シフト"
            applyShift()
        } else {
            applyPage()
        }
        KeyFeedback.attach(in: self)
        backgroundColor = KeyHitArea.backgroundColor
        keyGrid = stack
        // 「a」の左と「l」の右の余白まで届く距離
        hitArea = KeyHitArea(container: stack, limit: 24)
    }

    private func characterKey(_ character: Character) -> UIButton {
        let button = KeyboardView.makeKey(color: KeyboardView.keyColor)
        button.titleLabel?.font = .systemFont(ofSize: 22)
        button.setTitle(String(character), for: .normal)
        button.accessibilityIdentifier = String(character)
        button.addAction(UIAction { [weak self, weak button] _ in
            if let button { self?.characterTapped(button) }
        }, for: .touchUpInside)
        button.addAction(UIAction { [weak self, weak button] _ in
            if let button { self?.showPopup(for: button) }
        }, for: .touchDown)
        button.addAction(UIAction { [weak self, weak button] _ in
            if let button { self?.hidePopup(for: button) }
        }, for: [.touchUpInside, .touchUpOutside, .touchCancel])
        characterButtons.append(button)
        return button
    }

    private func characterTapped(_ button: UIButton) {
        guard let character = button.accessibilityIdentifier else { return }
        onAction?(.text(shift == .off ? character : character.uppercased()))
        if shift == .once {
            shift = .off
            applyShift()
        }
    }

    /// キーは指に隠れるので、押した文字を上に大きく出す。端のキーは内側へ寄せる
    private func showPopup(for button: UIButton) {
        popups.removeValue(forKey: ObjectIdentifier(button))?.removeFromSuperview()
        let key = button.convert(button.bounds, to: self)
        let size = CGSize(width: key.width * 1.7, height: 58)
        let label = UILabel(frame: CGRect(
            x: max(2, min(key.midX - size.width / 2, bounds.width - size.width - 2)),
            y: max(0, key.minY - size.height + 6), width: size.width, height: size.height))
        label.text = button.currentTitle
        label.font = .systemFont(ofSize: 32)
        label.textColor = .label
        label.textAlignment = .center
        label.backgroundColor = Self.popupColor
        label.layer.cornerRadius = 10
        label.clipsToBounds = true
        // 角を丸めて切り抜くと影が出ないので、影は外側のビューに付ける
        let popup = UIView(frame: label.frame)
        label.frame = popup.bounds
        popup.addSubview(label)
        popup.isUserInteractionEnabled = false
        popup.layer.shadowColor = UIColor.black.cgColor
        popup.layer.shadowOpacity = 0.35
        popup.layer.shadowOffset = CGSize(width: 0, height: 3)
        popup.layer.shadowRadius = 6
        addSubview(popup)
        popups[ObjectIdentifier(button)] = popup
    }

    private func hidePopup(for button: UIButton) {
        guard let popup = popups.removeValue(forKey: ObjectIdentifier(button)) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + KeyFeedback.releaseDelay) {
            popup.removeFromSuperview()
        }
    }

    /// 1 回押すと次の 1 文字だけ大文字、続けて 2 回で固定
    private func shiftTapped() {
        guard kind == .letters else {
            page = 1 - page
            return applyPage()
        }
        let isDouble = shiftTappedAt.map { Date().timeIntervalSince($0) < 0.4 } ?? false
        shiftTappedAt = Date()
        switch shift {
        case .off: shift = .once
        case .once: shift = isDouble ? .locked : .off
        case .locked: shift = .off
        }
        applyShift()
    }

    private func applyShift() {
        // システムのボタンは文字の差し替えをフェードするので、止めてすぐ切り替える（#233）
        UIView.performWithoutAnimation {
            for button in characterButtons {
                guard let letter = button.accessibilityIdentifier else { continue }
                button.setTitle(shift == .off ? letter : letter.uppercased(), for: .normal)
            }
            let symbol = shift == .locked ? "capslock.fill" : shift == .once ? "shift.fill" : "shift"
            shiftButton.setImage(UIImage(systemName: symbol), for: .normal)
            shiftButton.backgroundColor = shift == .off ? KeyboardView.functionKeyColor : KeyboardView.keyColor
            // 配置もこの中で済ませないと、後の配置で動きが付く。組み立て中はまだ大きさが無いので配置しない
            if window != nil { (characterButtons + [shiftButton]).forEach { $0.layoutIfNeeded() } }
        }
    }

    private func applyPage() {
        for (button, character) in zip(characterButtons, Self.numberPages[page].joined()) {
            button.setTitle(String(character), for: .normal)
            button.accessibilityIdentifier = String(character)
        }
        shiftButton.setTitle(page == 0 ? "#+=" : "123", for: .normal)
        shiftButton.accessibilityLabel = page == 0 ? "記号" : "数字"
    }

    private func functionKey(_ title: String, _ action: KeyAction) -> UIButton {
        let button = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 15)
        button.addAction(UIAction { [weak self] _ in self?.onAction?(action) }, for: .touchUpInside)
        return button
    }

    private func row(_ views: [UIView]) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.spacing = 5
        return stack
    }
}
