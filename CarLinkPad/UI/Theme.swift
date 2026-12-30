import AVFoundation
import UIKit

enum Theme {
    static let background = UIColor(red: 0x11 / 255, green: 0x13 / 255, blue: 0x18 / 255, alpha: 1)
    static let panel = UIColor(white: 1, alpha: 0.05)
    static let border = UIColor(white: 1, alpha: 0.10)
    static let text = UIColor(white: 0.96, alpha: 1)
    static let secondary = UIColor(white: 0.68, alpha: 1)
    static let cyan = UIColor(red: 0.20, green: 0.84, blue: 0.95, alpha: 1)
    static let amber = UIColor(red: 1.00, green: 0.72, blue: 0.25, alpha: 1)

    static func label(_ text: String = "", size: CGFloat = 17, weight: UIFont.Weight = .regular, color: UIColor = Theme.text) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.numberOfLines = 0
        return label
    }

    static func button(_ title: String, filled: Bool = false) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 18, bottom: 0, right: 18)
        button.layer.cornerRadius = 10
        button.backgroundColor = filled ? cyan : UIColor(white: 1, alpha: 0.08)
        button.setTitleColor(filled ? background : text, for: .normal)
        button.setTitleColor(secondary.withAlphaComponent(0.6), for: .disabled)
        button.heightAnchor.constraint(equalToConstant: 48).isActive = true
        return button
    }

    /// A translucent card. Plain alpha instead of live blur, which costs GPU time on an A7.
    static func card(_ views: [UIView]) -> UIView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = .vertical
        stack.spacing = 14
        stack.isLayoutMarginsRelativeArrangement = true
        stack.layoutMargins = UIEdgeInsets(top: 20, left: 22, bottom: 20, right: 22)
        let card = UIView()
        card.backgroundColor = panel
        card.layer.cornerRadius = 16
        card.layer.borderWidth = 1
        card.layer.borderColor = border.cgColor
        card.addSubview(stack)
        stack.pin(to: card)
        return card
    }
}

extension UIView {
    func pin(to other: UIView) {
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: other.leadingAnchor), trailingAnchor.constraint(equalTo: other.trailingAnchor),
            topAnchor.constraint(equalTo: other.topAnchor), bottomAnchor.constraint(equalTo: other.bottomAnchor)])
    }
}

/// Hosts the hardware video layer.
final class VideoView: UIView {
    override class var layerClass: AnyClass { return AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { return layer as! AVSampleBufferDisplayLayer }
}
