import UIKit

/// Transparent full-screen view that turns touches into HID reports in stream coordinates.
final class TouchCaptureView: UIView {
    /// `isMove` marks reports that may be skipped on a slow link; touch-down and lift-off must always arrive.
    var onReport: ((_ report: TouchReport, _ isMove: Bool) -> Void)?
    var videoSize = CGSize(width: 1280, height: 720)
    var targetSize = CGSize(width: 1280, height: 720)
    private var tracker = TouchTracker<ObjectIdentifier>()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityLabel = "CarPlay display"
        accessibilityTraits = .allowsDirectInteraction
    }

    required init?(coder: NSCoder) { fatalError("created in code only") }

    private var fit: AspectFit? { return AspectFit(view: bounds.size, video: videoSize, target: targetSize) }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let fit = fit else { return }
        var changed = false
        for touch in touches where fit.contains(touch.location(in: self)) {
            let point = fit.map(touch.location(in: self))
            changed = tracker.begin(ObjectIdentifier(touch), x: point.x, y: point.y) || changed
        }
        if changed { onReport?(tracker.report, false) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let fit = fit else { return }
        var changed = false
        for touch in touches {
            let point = fit.map(touch.location(in: self))
            changed = tracker.move(ObjectIdentifier(touch), x: point.x, y: point.y) || changed
        }
        if changed { onReport?(tracker.report, true) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches) }

    private func lift(_ touches: Set<UITouch>) {
        if let fit = fit {
            for touch in touches {
                let point = fit.map(touch.location(in: self))
                _ = tracker.move(ObjectIdentifier(touch), x: point.x, y: point.y)
            }
        }
        if let report = tracker.end(touches.map { ObjectIdentifier($0) }) { onReport?(report, false) }
    }
}
