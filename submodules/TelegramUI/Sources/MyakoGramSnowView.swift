import Foundation
import UIKit
import TelegramUIPreferences

// Decorative, touch-transparent particles. No timers, network or background work.
final class MyakoGramSnowView: UIView {
    private var flakes: [CALayer] = []
    private var observers: [NSObjectProtocol] = []
    private var configuration = MyakoGramSnowSettings()
    private var animationBounds = CGRect.zero
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false; accessibilityElementsHidden = true; clipsToBounds = true
        for name in [UIApplication.willResignActiveNotification, UIApplication.didBecomeActiveNotification, UIAccessibility.reduceMotionStatusDidChangeNotification, Notification.Name.NSProcessInfoPowerStateDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                self?.rebuild(active: notification.name != UIApplication.willResignActiveNotification && UIApplication.shared.applicationState == .active)
            })
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }
    func update(_ settings: MyakoGramSnowSettings) {
        if settings != configuration || flakes.isEmpty { configuration = settings; rebuild(active: UIApplication.shared.applicationState == .active) }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        if animationBounds.size != bounds.size {
            rebuild(active: UIApplication.shared.applicationState == .active)
        }
    }
    private func rebuild(active: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for flake in flakes { flake.removeAllAnimations(); flake.removeFromSuperlayer() }
        flakes.removeAll()
        animationBounds = bounds
        defer { CATransaction.commit() }
        guard configuration.enabled, configuration.effectiveCount > 0, active, !bounds.isEmpty, !UIAccessibility.isReduceMotionEnabled else { return }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { output in
            let context = output.cgContext
            let color = configuration.brandColor ? UIColor(red: 168 / 255.0, green: 85 / 255.0, blue: 247 / 255.0, alpha: 1) : UIColor.white
            context.setStrokeColor(color.cgColor); context.setLineWidth(1.5); context.setLineCap(.round)
            context.translateBy(x: 10, y: 10)
            for _ in 0..<6 {
                context.move(to: .zero); context.addLine(to: CGPoint(x: 0, y: -8))
                context.move(to: CGPoint(x: -2.5, y: -4)); context.addLine(to: CGPoint(x: 0, y: -6))
                context.addLine(to: CGPoint(x: 2.5, y: -4)); context.strokePath(); context.rotate(by: .pi / 3)
            }
        }
        let quantity = ProcessInfo.processInfo.isLowPowerModeEnabled ? min(25, configuration.effectiveCount) : configuration.effectiveCount
        let region = configuration.fullWidth ? bounds : CGRect(x: bounds.minX + bounds.width * 0.64, y: bounds.minY, width: bounds.width * 0.36, height: bounds.height)
        let clock = CACurrentMediaTime()
        for index in 0..<quantity {
            let flake = CALayer()
            let size: CGFloat = index.isMultiple(of: 2) ? 8.5 : 11
            flake.bounds = CGRect(x: 0, y: 0, width: size, height: size)
            flake.contents = image.cgImage
            flake.contentsScale = image.scale
            // Stratified columns cover the whole selected width even at low
            // density. Starting phases fill the height immediately on toggles.
            let column = (CGFloat(index) + CGFloat.random(in: 0.1...0.9)) / CGFloat(quantity)
            let x = region.minX + region.width * column
            let drift = CGFloat.random(in: -8...8)
            let duration = Double((bounds.height + 40) / (index.isMultiple(of: 2) ? 42 : 64))
            flake.position = CGPoint(x: x, y: -20)
            layer.addSublayer(flake)
            flakes.append(flake)
            let falling = CABasicAnimation(keyPath: "position")
            falling.fromValue = NSValue(cgPoint: CGPoint(x: x, y: bounds.minY - 20))
            falling.toValue = NSValue(cgPoint: CGPoint(x: min(region.maxX, max(region.minX, x + drift)), y: bounds.maxY + 20))
            falling.duration = duration
            falling.repeatCount = .infinity
            falling.timingFunction = CAMediaTimingFunction(name: .linear)
            falling.beginTime = flake.convertTime(clock, from: nil) - Double.random(in: 0..<duration)
            flake.add(falling, forKey: "fall")
            let turning = CABasicAnimation(keyPath: "transform.rotation.z")
            turning.fromValue = Double.random(in: 0...Double.pi * 2)
            turning.byValue = index.isMultiple(of: 2) ? Double.pi * 2 : -Double.pi * 2
            turning.duration = Double.random(in: 12...24)
            turning.repeatCount = .infinity
            turning.beginTime = falling.beginTime
            flake.add(turning, forKey: "turn")
        }
    }
}
