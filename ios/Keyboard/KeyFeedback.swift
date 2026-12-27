import UIKit

/// キーボードの入力ビュー。クリック音（`playInputClick`）は、このプロトコルに従うビューが無いと鳴らない
final class KeyboardInputView: UIInputView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }

    /// 振動はフルアクセスが無いと返らない
    fileprivate lazy var haptic = UIImpactFeedbackGenerator(style: .light, view: self)
}

/// 手入力の面のキーを押したときの手応え（クリック音・振動・押している色）
@MainActor
enum KeyFeedback {
    /// 指を離した後も色と拡大表示を残す時間。短く触れても見えるようにする
    static let releaseDelay: TimeInterval = 0.08

    /// クリック音と振動。音は iPhone の「キーボードのフィードバック」の設定に従う
    static func press(_ view: UIView) {
        UIDevice.current.playInputClick()
        var parent: UIView? = view
        while let current = parent, !(current is KeyboardInputView) { parent = current.superview }
        (parent as? KeyboardInputView)?.haptic.impactOccurred()
    }

    /// `view` の中のすべてのボタンに手応えを付ける。削除キーとフリックの面の「空白」は自分で返すので除く
    static func attach(in view: UIView) {
        if let button = view as? UIButton {
            if !(button is DeleteKey || button is SpaceKey) { attach(to: button) }
            return
        }
        view.subviews.forEach(attach(in:))
    }

    private static func attach(to button: UIButton) {
        // 背景色はシフトや「確定」が書き換えるので、色は文字の下に重ねて示す
        let cover = UIView()
        cover.backgroundColor = .systemBlue
        cover.layer.cornerRadius = 6
        cover.isUserInteractionEnabled = false
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.isHidden = true
        button.insertSubview(cover, at: 0)
        var generation = 0
        button.addAction(UIAction { [weak button, weak cover] _ in
            guard let button, let cover else { return }
            press(button)
            generation += 1
            cover.frame = button.bounds
            cover.isHidden = false
        }, for: .touchDown)
        button.addAction(UIAction { [weak cover] _ in
            let released = generation
            DispatchQueue.main.asyncAfter(deadline: .now() + releaseDelay) {
                // 離してすぐ押し直したときは、消さない
                if released == generation { cover?.isHidden = true }
            }
        }, for: [.touchUpInside, .touchUpOutside, .touchCancel])
    }
}
