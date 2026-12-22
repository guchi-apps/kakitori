import UIKit

/// 英字 QWERTY の面。予測や自動修正はしない
final class AlphabetKeyboardView: UIView {
    private enum Shift { case off, once, locked }

    var onAction: ((KeyAction) -> Void)?
    let globeButton = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)

    private var shift = Shift.off
    private var shiftTappedAt: Date?
    private var letterButtons: [UIButton] = []
    private let shiftButton = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)

    override init(frame: CGRect) {
        super.init(frame: frame)
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    private func build() {
        let top = row("qwertyuiop".map(letterKey))
        top.distribution = .fillEqually
        let middle = row("asdfghjkl".map(letterKey))
        middle.distribution = .fillEqually
        middle.isLayoutMarginsRelativeArrangement = true
        middle.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 18)

        shiftButton.addAction(UIAction { [weak self] _ in self?.shiftTapped() }, for: .touchUpInside)
        shiftButton.accessibilityLabel = "シフト"
        let delete = KeyboardView.makeKey(color: KeyboardView.functionKeyColor)
        delete.setImage(UIImage(systemName: "delete.left"), for: .normal)
        delete.accessibilityLabel = "削除"
        delete.addAction(UIAction { [weak self] _ in self?.onAction?(.deleteDown) }, for: .touchDown)
        delete.addAction(UIAction { [weak self] _ in self?.onAction?(.deleteUp) },
                         for: [.touchUpInside, .touchUpOutside, .touchCancel])
        let letters = "zxcvbnm".map(letterKey)
        let bottomLetters = row([shiftButton] + letters + [delete])
        bottomLetters.distribution = .fill

        let number = functionKey("123", .switchFace(.number))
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
        let bottom = row([globeButton, number, kana, voice, space, enter])
        bottom.distribution = .fill

        let stack = UIStackView(arrangedSubviews: [top, middle, bottomLetters, bottom])
        stack.axis = .vertical
        stack.spacing = 8
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        var constraints = [
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 50),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            shiftButton.widthAnchor.constraint(equalTo: delete.widthAnchor),
            enter.widthAnchor.constraint(equalToConstant: 76),
        ]
        constraints += letters.dropFirst().map { $0.widthAnchor.constraint(equalTo: letters[0].widthAnchor) }
        constraints.append(shiftButton.widthAnchor.constraint(equalTo: letters[0].widthAnchor, multiplier: 1.4))
        constraints += [globeButton, number, kana, voice].map { $0.widthAnchor.constraint(equalToConstant: 42) }
        NSLayoutConstraint.activate(constraints)
        applyShift()
    }

    private func letterKey(_ character: Character) -> UIButton {
        let button = KeyboardView.makeKey(color: KeyboardView.keyColor)
        button.titleLabel?.font = .systemFont(ofSize: 22)
        button.accessibilityIdentifier = String(character)
        button.addAction(UIAction { [weak self] _ in self?.letterTapped(String(character)) }, for: .touchUpInside)
        letterButtons.append(button)
        return button
    }

    private func letterTapped(_ letter: String) {
        onAction?(.text(shift == .off ? letter : letter.uppercased()))
        if shift == .once {
            shift = .off
            applyShift()
        }
    }

    /// 1 回押すと次の 1 文字だけ大文字、続けて 2 回で固定
    private func shiftTapped() {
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
        for button in letterButtons {
            guard let letter = button.accessibilityIdentifier else { continue }
            button.setTitle(shift == .off ? letter : letter.uppercased(), for: .normal)
        }
        let symbol = shift == .locked ? "capslock.fill" : shift == .once ? "shift.fill" : "shift"
        shiftButton.setImage(UIImage(systemName: symbol), for: .normal)
        shiftButton.backgroundColor = shift == .off ? KeyboardView.functionKeyColor : KeyboardView.keyColor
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
