import UIKit

/// 削除キー。指を離すと 1 文字消し、押し続けると連続で消す。
/// 左へ滑らせて指を離すと 1 行消す（離す前に指を戻せば、何も消さない）。
/// 押した瞬間には消さない（滑らせる操作の前に 1 文字消えないように。#137）
final class DeleteKey: UIButton {
    var onAction: ((KeyAction) -> Void)?
    /// クリック音と振動を返すか。声の面では返さない
    var givesFeedback = true

    /// 左へこれだけ滑らせたら、離したときに 1 行消す
    private static let swipeDistance: CGFloat = 40
    /// ここまで滑らせたら、1 文字ずつの連続削除を止める
    private static let repeatStopDistance: CGFloat = 16

    private var startX: CGFloat = 0
    private var isRepeating = false
    /// 一度でも行削除の位置まで滑らせたら、指を戻しても 1 文字も消さない
    private var didArm = false
    private var bubble: UILabel?
    private var isArmed = false {
        didSet {
            guard isArmed != oldValue else { return }
            if isArmed { didArm = true }
            backgroundColor = isArmed ? .label : KeyboardView.functionKeyColor
            tintColor = isArmed ? .systemBackground : .label
            if isArmed { showBubble() } else { hideBubble() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        KeyboardView.styleKey(self, color: KeyboardView.functionKeyColor)
        setImage(UIImage(systemName: "delete.left"), for: .normal)
        accessibilityLabel = "削除"
        // VoiceOver は滑らせられないので、アクションからも 1 行消せるようにする
        accessibilityCustomActions = [UIAccessibilityCustomAction(name: "1行削除") { [weak self] _ in
            self?.tap(then: .deleteLine)
            return true
        }]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        startX = touch.location(in: self).x
        isArmed = false
        didArm = false
        isRepeating = true
        if givesFeedback { KeyFeedback.press(self) }
        onAction?(.deleteDown)
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let distance = startX - touch.location(in: self).x
        if distance >= Self.repeatStopDistance { stopRepeating() }
        isArmed = distance >= Self.swipeDistance
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        let deletesLine = isArmed
        isArmed = false
        stopRepeating()
        if deletesLine {
            onAction?(.deleteLine)
        } else if !didArm {
            onAction?(.deleteTap)
        }
    }

    override func cancelTracking(with event: UIEvent?) {
        isArmed = false
        stopRepeating()
    }

    /// VoiceOver のダブルタップは 1 文字消す
    override func accessibilityActivate() -> Bool {
        tap(then: .deleteTap)
        return true
    }

    private func tap(then action: KeyAction) {
        onAction?(.deleteDown)
        onAction?(.deleteUp)
        onAction?(action)
    }

    private func stopRepeating() {
        guard isRepeating else { return }
        isRepeating = false
        onAction?(.deleteUp)
    }

    /// キーは指に隠れるので、左側に出す
    private func showBubble() {
        var face: UIView = self
        while let parent = face.superview, !(parent is UIInputView) { face = parent }
        let label = UILabel()
        label.text = "← 離すと1行削除"
        label.font = .systemFont(ofSize: 14)
        label.textColor = .systemBackground
        label.textAlignment = .center
        label.backgroundColor = .label
        label.layer.cornerRadius = 8
        label.clipsToBounds = true
        let key = convert(bounds, to: face)
        let width = label.intrinsicContentSize.width + 24
        label.frame = CGRect(x: max(0, key.minX - width - 8), y: key.minY, width: width, height: key.height)
        face.addSubview(label)
        bubble = label
    }

    private func hideBubble() {
        bubble?.removeFromSuperview()
        bubble = nil
    }
}
