import Foundation
import UIKit
import TelegramUIPreferences

// Decorative, touch-transparent particles. No timers, network or background work.
final class MyakoGramSnowView: UIView {
    private var emitter: CAEmitterLayer?
    private var observers: [NSObjectProtocol] = []
    private var configuration = MyakoGramSnowSettings()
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
        if settings != configuration || emitter == nil { configuration = settings; rebuild(active: UIApplication.shared.applicationState == .active) }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        emitter?.frame = bounds
        emitter?.emitterPosition = CGPoint(x: bounds.midX, y: -16)
        emitter?.emitterSize = CGSize(width: bounds.width + 80, height: 1)
    }
    private func rebuild(active: Bool) {
        emitter?.removeFromSuperlayer(); emitter = nil
        guard configuration.enabled, configuration.effectiveCount > 0, active, !UIAccessibility.isReduceMotionEnabled else { return }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { output in
            let context = output.cgContext
            context.setStrokeColor(UIColor.white.cgColor); context.setLineWidth(1.3); context.setLineCap(.round)
            context.translateBy(x: 10, y: 10)
            for _ in 0..<6 {
                context.move(to: .zero); context.addLine(to: CGPoint(x: 0, y: -8))
                context.move(to: CGPoint(x: -2.5, y: -4)); context.addLine(to: CGPoint(x: 0, y: -6))
                context.addLine(to: CGPoint(x: 2.5, y: -4)); context.strokePath(); context.rotate(by: .pi / 3)
            }
        }
        let quantity = ProcessInfo.processInfo.isLowPowerModeEnabled ? min(25, configuration.effectiveCount) : configuration.effectiveCount
        let layer = CAEmitterLayer(); layer.frame = bounds; layer.emitterShape = .line; layer.renderMode = .unordered
        layer.emitterPosition = CGPoint(x: bounds.midX, y: -16); layer.emitterSize = CGSize(width: bounds.width + 80, height: 1)
        layer.emitterCells = (0..<2).map { depth in
            let cell = CAEmitterCell(); cell.contents = image.cgImage; cell.birthRate = Float(quantity) / 32
            cell.lifetime = 16; cell.lifetimeRange = 2; cell.velocity = CGFloat(depth == 0 ? 34 : 58)
            cell.velocityRange = 12; cell.emissionLongitude = .pi / 2; cell.emissionRange = .pi / 8
            cell.scale = depth == 0 ? 0.22 : 0.4; cell.scaleRange = 0.12
            cell.spinRange = 1.2; cell.alphaSpeed = -0.035
            cell.color = (depth == 0 ? UIColor(white: 0.7, alpha: 0.5) : UIColor(red: 0.72, green: 0.6, blue: 0.95, alpha: 0.8)).cgColor
            return cell
        }
        self.layer.addSublayer(layer); emitter = layer
    }
}
