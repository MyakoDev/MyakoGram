import UIKit

public final class MyakoGramChatListBackgroundView: UIView {
    private let imageView = UIImageView()
    private let dimView = UIView()
    private var loadedFile: String?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        dimView.backgroundColor = .black
        addSubview(imageView)
        addSubview(dimView)
    }
    required public init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func update(dark: Bool, baseColor: UIColor? = nil) {
        let appearance = MyakoGramAppearance.shared
        let settings = appearance.settings
        isHidden = settings.backgroundFile == nil
        backgroundColor = baseColor ?? (dark ? .black : .white)
        if loadedFile != settings.backgroundFile {
            loadedFile = settings.backgroundFile
            imageView.image = appearance.backgroundURL.flatMap { UIImage(contentsOfFile: $0.path) }
        }
        imageView.alpha = CGFloat(settings.backgroundOpacity)
        dimView.alpha = CGFloat(settings.backgroundDimming)
    }
    public override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
        dimView.frame = bounds
    }
    public func preview(opacity: CGFloat, dimming: CGFloat) {
        imageView.alpha = min(1, max(0, opacity))
        dimView.alpha = min(0.85, max(0, dimming))
    }
}
