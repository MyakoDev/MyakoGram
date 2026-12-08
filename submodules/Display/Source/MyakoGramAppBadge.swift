import UIKit

// Render at screen scale, within the original badge's footprint. No new view
// above the system status bar and no changes to device visibility rules.
func myakoGramAppBadge(size: CGSize) -> UIImage {
    return UIGraphicsImageRenderer(size: size).image { renderer in
        let context = renderer.cgContext
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: 1.0, dy: 1.0)
        let accent = UIColor(red: 168.0 / 255.0, green: 85.0 / 255.0, blue: 247.0 / 255.0, alpha: 1.0)
        context.setShadow(offset: .zero, blur: 2.0, color: accent.withAlphaComponent(0.35).cgColor)
        let capsule = UIBezierPath(roundedRect: bounds, cornerRadius: bounds.height / 2.0)
        UIColor(red: 16.0 / 255.0, green: 10.0 / 255.0, blue: 24.0 / 255.0, alpha: 1.0).setFill()
        capsule.fill()
        context.setShadow(offset: .zero, blur: 0.0, color: nil)
        UIColor(red: 112.0 / 255.0, green: 37.0 / 255.0, blue: 168.0 / 255.0, alpha: 1.0).setStroke()
        capsule.lineWidth = 0.6
        capsule.stroke()

        // Two angular ribbons form an M, independently of other app icons.
        context.saveGState()
        context.translateBy(x: 8.0, y: (size.height - 12.0) / 2.0)
        let left = UIBezierPath()
        left.move(to: CGPoint(x: 0, y: 12))
        left.addLine(to: CGPoint(x: 5, y: 0))
        left.addLine(to: CGPoint(x: 9, y: 7))
        left.addLine(to: CGPoint(x: 6, y: 9))
        left.addLine(to: CGPoint(x: 5, y: 5))
        left.close()
        UIColor.white.setFill()
        left.fill()
        let right = UIBezierPath()
        right.move(to: CGPoint(x: 6, y: 7))
        right.addLine(to: CGPoint(x: 16, y: 0))
        right.addLine(to: CGPoint(x: 12, y: 12))
        right.addLine(to: CGPoint(x: 9, y: 12))
        right.addLine(to: CGPoint(x: 11, y: 6))
        right.addLine(to: CGPoint(x: 8, y: 9))
        right.close()
        accent.setFill()
        right.fill()
        context.restoreGState()

        UIColor.white.withAlphaComponent(0.35).setFill()
        context.fill(CGRect(x: 28, y: 6, width: 0.5, height: max(0, size.height - 12)))
        let text = "MyakoGram" as NSString
        let textX: CGFloat = 33.0
        let availableWidth = max(1.0, bounds.maxX - textX - 6.0)
        var attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 10.0, weight: .semibold), .foregroundColor: UIColor.white]
        let naturalSize = text.size(withAttributes: attributes)
        let fontSize = min(10.0, 10.0 * availableWidth / max(1.0, naturalSize.width))
        attributes[.font] = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
        let textSize = text.size(withAttributes: attributes)
        text.draw(at: CGPoint(x: textX, y: floor((size.height - textSize.height) / 2.0)), withAttributes: attributes)
    }
}
