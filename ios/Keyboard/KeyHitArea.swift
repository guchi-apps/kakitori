import UIKit

/// すき間で離したタップも「キーの中で離した」と扱えるボタン
class KeyButton: UIButton {
    /// 枠の外側へ広げる幅。どのキーに触れたかは面の `hitTest`（`KeyHitArea`）が決めるので、隣のキーと重なってよい
    var outerMargin: CGFloat = 0

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -outerMargin, dy: -outerMargin).contains(point)
    }
}

/// キーのすき間と端の余白に触れたとき、いちばん近いキーへ渡す（#352）
@MainActor
struct KeyHitArea {
    /// 透明な場所へのタッチは、iOS がキーボードに渡さないことがあるとされる。面の背景に敷く、見えない程度の色
    static let backgroundColor = UIColor(white: 0.5, alpha: 0.01)

    private let keys: [UIControl]
    /// これより離れたキーには渡さない。候補の一覧で近くのキーが隠れている間に、遠くのキーを押さないようにする
    private let limit: CGFloat

    /// `container` の中のすべてのキーを対象にする
    init(container: UIView, limit: CGFloat) {
        keys = Self.controls(in: container)
        self.limit = limit
        for case let key as KeyButton in keys { key.outerMargin = limit }
    }

    /// `hit` は標準の当たり判定の結果。一覧やほかのボタンに当たっていれば、そのまま返す
    func resolve(_ point: CGPoint, in face: UIView, hit: UIView?) -> UIView? {
        if let hit, hit !== face, !(hit is UIStackView), !keys.contains(where: { $0 === hit }) { return hit }
        var nearest: (key: UIControl, distance: CGFloat)?
        for key in keys where key.isEnabled && Self.isVisible(key, in: face) {
            let frame = key.convert(key.bounds, to: face)
            let distance = hypot(max(frame.minX - point.x, 0, point.x - frame.maxX),
                                 max(frame.minY - point.y, 0, point.y - frame.maxY))
            if distance <= limit, distance < nearest?.distance ?? .infinity { nearest = (key, distance) }
        }
        return nearest?.key ?? hit
    }

    private static func controls(in view: UIView) -> [UIControl] {
        if let control = view as? UIControl { return [control] }
        return view.subviews.flatMap(controls(in:))
    }

    private static func isVisible(_ key: UIView, in face: UIView) -> Bool {
        var view: UIView? = key
        while let current = view, current !== face {
            if current.isHidden || current.alpha <= 0.01 || !current.isUserInteractionEnabled { return false }
            view = current.superview
        }
        return true
    }
}
