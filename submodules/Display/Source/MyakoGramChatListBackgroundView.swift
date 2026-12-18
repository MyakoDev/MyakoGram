import UIKit
import CoreImage
import ImageIO

public final class MyakoGramBackgroundRenderTask {
    private let lock = NSLock()
    private var cancelled = false

    public func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    fileprivate var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

public final class MyakoGramRenderedBackground {
    public let image: UIImage
    public let jpegData: Data
    public let identifier = Int64.random(in: Int64.min ... Int64.max)

    fileprivate init(image: UIImage, jpegData: Data) {
        self.image = image; self.jpegData = jpegData
    }
}

// Render one static image off the UI thread, not a live blur over scrolling rows.
// Views and native chat wallpapers share the same bounded cache. No source photo
// or filters are read/run from layoutSubviews or animation frames.
public final class MyakoGramBackgroundRenderer {
    public static let shared = MyakoGramBackgroundRenderer()
    private let queue = DispatchQueue(label: "MyakoGram.background-render", qos: .userInitiated)
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let cache = NSCache<NSString, MyakoGramRenderedBackground>()
    private let sources = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 4; cache.totalCostLimit = 24 * 1024 * 1024
        sources.countLimit = 1; sources.totalCostLimit = 8 * 1024 * 1024
    }

    fileprivate static func key(settings: MyakoGramAppearanceSettings, baseColor: UIColor) -> String {
        let settings = settings.normalized
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        baseColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        return "\(settings.backgroundFile ?? "")|\(Int((settings.backgroundBlur * 100).rounded()))|\(Int((settings.backgroundOpacity * 100).rounded()))|\(r),\(g),\(b),\(a)"
    }

    // Completion runs on the render queue. Callers deliver UI work to main.
    @discardableResult
    public func render(settings: MyakoGramAppearanceSettings, baseColor: UIColor, delay: Double = 0, completion: @escaping (MyakoGramRenderedBackground?) -> Void) -> MyakoGramBackgroundRenderTask {
        let task = MyakoGramBackgroundRenderTask()
        let settings = settings.normalized
        let key = Self.key(settings: settings, baseColor: baseColor) as NSString
        let url = MyakoGramAppearance.shared.backgroundURL
        queue.asyncAfter(deadline: .now() + delay) { [self] in
            guard !task.isCancelled else { return }
            autoreleasepool {
                if let cached = cache.object(forKey: key) { completion(cached); return }
                guard let file = settings.backgroundFile, let url, url.lastPathComponent == file else { completion(nil); return }
                let sourceKey = file as NSString
                let image: UIImage
                if let cached = sources.object(forKey: sourceKey) { image = cached }
                else {
                    guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                          let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1440, kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { completion(nil); return }
                    image = UIImage(cgImage: cgImage)
                    sources.setObject(image, forKey: sourceKey, cost: cgImage.width * cgImage.height * 4)
                }
                guard !task.isCancelled, let cgImage = image.cgImage else { return }
                var photo = image
                let radius = (settings.backgroundBlur * 100).rounded() / 100 * 48
                if radius > 0 {
                    let input = CIImage(cgImage: cgImage)
                    let output = input.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius]).cropped(to: input.extent)
                    guard let blurred = context.createCGImage(output, from: input.extent) else { completion(nil); return }
                    photo = UIImage(cgImage: blurred)
                }
                guard !task.isCancelled else { return }
                let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
                let opacity = CGFloat((settings.backgroundOpacity * 100).rounded() / 100)
                let composed = UIGraphicsImageRenderer(size: image.size, format: format).image { renderer in
                    baseColor.setFill(); renderer.fill(CGRect(origin: .zero, size: image.size))
                    photo.draw(in: CGRect(origin: .zero, size: image.size), blendMode: .normal, alpha: opacity)
                }
                guard !task.isCancelled else { return }
                guard let data = composed.jpegData(compressionQuality: 0.9) else { completion(nil); return }
                let result = MyakoGramRenderedBackground(image: composed, jpegData: data)
                cache.setObject(result, forKey: key, cost: cgImage.width * cgImage.height * 4 + data.count)
                completion(result)
            }
        }
        return task
    }
}

public final class MyakoGramChatListBackgroundView: UIView {
    private let imageView = UIImageView()
    private var requestedKey: String?
    private var renderTask: MyakoGramBackgroundRenderTask?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false; clipsToBounds = true
        imageView.contentMode = .scaleAspectFill; imageView.clipsToBounds = true
        addSubview(imageView)
    }
    required public init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { renderTask?.cancel() }

    public func update(dark: Bool, baseColor: UIColor? = nil) {
        let settings = MyakoGramAppearance.shared.settings
        isHidden = settings.backgroundFile == nil
        backgroundColor = baseColor ?? (dark ? .black : .white)
        render(settings: settings, delay: 0)
    }

    private func render(settings: MyakoGramAppearanceSettings, delay: Double) {
        let color = backgroundColor ?? .black
        let key = MyakoGramBackgroundRenderer.key(settings: settings, baseColor: color)
        guard key != requestedKey else { return }
        requestedKey = key; renderTask?.cancel()
        guard settings.backgroundFile != nil else { imageView.image = nil; return }
        renderTask = MyakoGramBackgroundRenderer.shared.render(settings: settings, baseColor: color, delay: delay) { [weak self] result in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.requestedKey == key else { return }
                self.imageView.image = result?.image
            }
        }
    }

    public override func layoutSubviews() { super.layoutSubviews(); imageView.frame = bounds }

    public func preview(opacity: CGFloat, blur: CGFloat) {
        var settings = MyakoGramAppearance.shared.settings
        settings.backgroundOpacity = Double(opacity); settings.backgroundBlur = Double(blur)
        render(settings: settings, delay: 0.08)
    }
}
