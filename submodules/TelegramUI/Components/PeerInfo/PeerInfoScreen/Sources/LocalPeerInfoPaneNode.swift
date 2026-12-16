import Foundation
import UIKit
import ImageIO
import Display
import AsyncDisplayKit
import SwiftSignalKit
import Postbox
import TelegramCore
import AccountContext
import TelegramPresentationData
import PeerInfoPaneNode
import ComponentFlow
import GiftItemComponent
import TabSelectorComponent
import CollectionTabItemComponent

// The native container moves its child above the tab origin by topInset.
// Only paint the content below that inset so profile actions remain visible.
private func localPeerInfoPaneBackgroundFrame(size: CGSize, topInset: CGFloat) -> CGRect {
    let top = min(max(0.0, topInset), max(0.0, size.height))
    return CGRect(x: 0.0, y: top, width: size.width, height: max(0.0, size.height - top))
}

private func localProfileGiftRibbon(_ gift: StarGift) -> GiftItemComponent.Ribbon? {
    guard case let .unique(value) = gift else { return nil }
    var color: GiftItemComponent.Ribbon.Color = .blue
    for attribute in value.attributes {
        if case let .backdrop(_, _, innerColor, outerColor, _, _, _) = attribute {
            color = .custom(outerColor, innerColor)
            break
        }
    }
    return GiftItemComponent.Ribbon(text: "#\(value.number)", font: .monospaced, color: color)
}

// Uses the native profile's tabs and scrolling contract, with device-only data.
final class LocalPeerInfoPaneNode: ASDisplayNode, PeerInfoPaneNode, UIScrollViewDelegate {
    private let context: AccountContext
    private let profile: LocalPeerInfoProfile
    private let key: PeerInfoPaneKey
    private let backgroundNode = ASDisplayNode()
    private let scroll = UIScrollView()
    private let selector = ComponentView<Empty>()
    private let empty = UILabel()
    private var cards: [UUID: ComponentView<Empty>] = [:]
    private var mediaButtons: [Int32: LocalProfileMediaButton] = [:]
    private var publicationButtons: [Int32: LocalProfileMediaButton] = [:]
    private var publicationTokens: [Int32: String] = [:]
    private var snapshots: [(LocalDemoGift, ProfileGiftsContext.State.StarGift)] = []
    private var selectedCollection: Int32 = 0
    private let changed = MetaDisposable()
    private let statusValue = Promise<PeerInfoStatusData?>(nil)
    private var params: (CGSize, CGFloat, CGFloat, CGFloat, PresentationData)?
    private let didScroll: () -> Void
    private var lastStatus: PeerInfoStatusData?
    private var newestFirst = false
    weak var parentController: ViewController?
    var isReady: Signal<Bool, NoError> { .single(true) }
    var status: Signal<PeerInfoStatusData?, NoError> { statusValue.get() }
    var tabBarOffsetUpdated: ((ContainedViewLayoutTransition) -> Void)?
    var tabBarOffset: CGFloat { 0 }
    init(context: AccountContext, profile: LocalPeerInfoProfile, key: PeerInfoPaneKey, didScroll: @escaping () -> Void) {
        self.context = context; self.profile = profile; self.key = key; self.didScroll = didScroll
        super.init()
        self.isOpaque = false
        self.backgroundColor = .clear
        backgroundNode.isLayerBacked = true
        self.addSubnode(backgroundNode)
        scroll.isOpaque = false; scroll.backgroundColor = .clear
        self.view.addSubview(scroll); self.view.addSubview(empty)
        scroll.delegate = self; scroll.alwaysBounceVertical = true
        empty.textAlignment = .center; empty.numberOfLines = 0; empty.font = Font.regular(16)
        changed.set((profile.store.updates |> deliverOnMainQueue).start(next: { [weak self] _ in
            guard let self else { return }
            self.snapshots = (profile.chat?.gifts ?? []).compactMap { gift in profile.giftSnapshot(gift).map { (gift, $0) } }
            self.layoutContents()
        }))
    }
    deinit { changed.dispose() }
    func update(size: CGSize, topInset: CGFloat, sideInset: CGFloat, bottomInset: CGFloat, deviceMetrics: DeviceMetrics, visibleHeight: CGFloat, isScrollingLockedAtTop: Bool, expandProgress: CGFloat, navigationHeight: CGFloat, presentationData: PresentationData, synchronous: Bool, transition: ContainedViewLayoutTransition) {
        params = (size, topInset, sideInset, bottomInset, presentationData)
        backgroundNode.backgroundColor = presentationData.theme.list.blocksBackgroundColor
        transition.updateFrame(node: backgroundNode, frame: localPeerInfoPaneBackgroundFrame(size: size, topInset: topInset))
        scroll.frame = CGRect(origin: .zero, size: size)
        if isScrollingLockedAtTop { scroll.contentOffset = .zero }
        scroll.isScrollEnabled = !isScrollingLockedAtTop
        layoutContents()
    }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { layoutContents(); didScroll() }
    private func layoutContents() {
        guard let (size, top, side, bottom, data) = params, let chat = profile.chat else { return }
        let inset = side + 16
        let width = floor((size.width - inset * 2 - 16) / 3)
        guard width > 0 else { return }
        var y = top + 8
        let ru = data.strings.baseLanguageCode.hasPrefix("ru")
        empty.textColor = data.theme.list.itemSecondaryTextColor
        empty.frame = CGRect(x: inset, y: top + 90, width: size.width - inset * 2, height: 80)
        if key == .gifts {
            let collections = chat.giftCollections ?? []
            if selectedCollection != 0 && !collections.contains(where: { $0.id == selectedCollection }) { selectedCollection = 0 }
            var tabs = [TabSelectorComponent.Item(id: AnyHashable(Int32(0)), title: data.strings.PeerInfo_Gifts_Collections_All)]
            tabs += collections.map { collection in
                let icon = collection.iconData.flatMap { PostboxDecoder(buffer: MemoryBuffer(data: $0)).decodeRootObject() as? TelegramMediaFile }
                return TabSelectorComponent.Item(id: AnyHashable(collection.id), content: .component(AnyComponent(CollectionTabItemComponent(context: context, icon: icon.map { .collection($0) }, title: collection.title, theme: data.theme))))
            }
            let selectorSize = selector.update(transition: .immediate, component: AnyComponent(TabSelectorComponent(context: context, colors: TabSelectorComponent.Colors(foreground: data.theme.list.itemPrimaryTextColor, selection: data.theme.list.itemSecondaryTextColor.withMultipliedAlpha(0.15), simple: true), theme: data.theme, customLayout: TabSelectorComponent.CustomLayout(font: Font.medium(15), height: 34), items: tabs, selectedId: AnyHashable(selectedCollection), setSelectedId: { [weak self] id in
                guard let self, let value = id.base as? Int32 else { return }
                self.selectedCollection = value; self.scroll.contentOffset = .zero; self.layoutContents()
            })), environment: {}, containerSize: CGSize(width: size.width - inset * 2, height: 44))
            if let view = selector.view { if view.superview == nil { scroll.addSubview(view) }; view.frame = CGRect(x: inset, y: y, width: selectorSize.width, height: selectorSize.height) }
            y += selectorSize.height + 16
            var values = snapshots.filter { selectedCollection == 0 || ($0.1.collectionIds ?? []).contains(selectedCollection) }
            if newestFirst { values.sort { $0.1.date > $1.1.date } }
            var valid = Set<UUID>()
            let visible = scroll.bounds.insetBy(dx: 0, dy: -200)
            for (index, pair) in values.enumerated() {
                let (gift, snapshot) = pair
                let frame = CGRect(x: inset + CGFloat(index % 3) * (width + 8), y: y + CGFloat(index / 3) * (width + 8), width: width, height: width)
                guard visible.intersects(frame) else { continue }
                valid.insert(gift.id)
                let subject: GiftItemComponent.Subject
                switch snapshot.gift {
                case let .generic(value): subject = .starGift(gift: value, price: "")
                case let .unique(value): subject = .uniqueGift(gift: value, price: nil)
                }
                let sender: GiftItemComponent.Peer?
                switch snapshot.gift {
                case .unique: sender = nil
                case .generic: sender = snapshot.nameHidden ? .anonymous : (profile.giftSender(gift).map { .peer($0) } ?? .anonymous)
                }
                let card = cards[gift.id] ?? ComponentView<Empty>(); cards[gift.id] = card
                let _ = card.update(transition: .immediate, component: AnyComponent(GiftItemComponent(context: context, style: .glass, theme: data.theme, strings: data.strings, peer: sender, subject: subject, ribbon: localProfileGiftRibbon(snapshot.gift), mode: .profile, allowAnimations: false, action: { [weak self] in
                    guard let self, let parent = self.parentController else { return }; self.profile.action(parent, .gift(gift.id))
                })), environment: {}, containerSize: frame.size)
                if let view = card.view { if view.superview == nil { scroll.addSubview(view) }; view.frame = frame }
            }
            for id in Array(cards.keys) where !valid.contains(id) { cards.removeValue(forKey: id)?.view?.removeFromSuperview() }
            y += CGFloat((values.count + 2) / 3) * (width + 8)
            empty.isHidden = !values.isEmpty; empty.text = ru ? "Пока нет подарков" : "No gifts yet"
            let status = PeerInfoStatusData(text: data.strings.SharedMedia_GiftCount(Int32(snapshots.count)), isActivity: true, key: .gifts)
            if status != lastStatus { lastStatus = status; statusValue.set(.single(status)) }

        } else if key == .stories {
            let values = chat.publications ?? []
            var valid = Set<Int32>()
            let visible = scroll.bounds.insetBy(dx: 0, dy: -200)
            let height = floor(width * 1.4)
            for (index, item) in values.enumerated() {
                let frame = CGRect(x: inset + CGFloat(index % 3) * (width + 8), y: y + CGFloat(index / 3) * (height + 8), width: width, height: height)
                guard visible.intersects(frame) else { continue }
                valid.insert(item.id)
                let button: LocalProfileMediaButton
                if let current = publicationButtons[item.id] { button = current }
                else {
                    button = LocalProfileMediaButton(); publicationButtons[item.id] = button; scroll.addSubview(button)
                }
                if publicationTokens[item.id] != item.thumbnail {
                    let image = (try? profile.store.file(item.thumbnail)).flatMap { UIImage(contentsOfFile: $0.path) }
                    button.setImage(image, for: .normal)
                    publicationTokens[item.id] = item.thumbnail
                }
                button.frame = frame; button.layer.cornerRadius = 4; button.clipsToBounds = true
                button.backgroundColor = data.theme.list.itemBlocksBackgroundColor
                button.setTitleColor(.white, for: .normal)
                button.setTitle(nil, for: .normal)
                if let duration = item.videoDuration {
                    let seconds = max(0, Int(duration.isFinite ? min(duration, 86400) : 0))
                    button.setTitle(String(format: "%d:%02d", seconds / 60, seconds % 60), for: .normal)
                    button.titleLabel?.font = Font.semibold(12)
                    button.titleLabel?.layer.shadowColor = UIColor.black.cgColor
                    button.titleLabel?.layer.shadowOpacity = 0.9
                    button.titleLabel?.layer.shadowRadius = 2
                    button.contentVerticalAlignment = .bottom; button.contentHorizontalAlignment = .right
                }
            }
            for id in Array(publicationButtons.keys) where !valid.contains(id) { publicationButtons.removeValue(forKey: id)?.removeFromSuperview(); publicationTokens.removeValue(forKey: id) }
            y += CGFloat((values.count + 2) / 3) * (height + 8)
            empty.isHidden = !values.isEmpty
            empty.text = chat.publicationImportReport?.summary(russian: ru) ?? (ru ? "Нет публикаций" : "No posts")
            empty.frame.size.height = max(80, empty.sizeThatFits(CGSize(width: empty.frame.width, height: 300)).height)
        } else {
            let messages = profile.store.messages(chat).filter { key == .savedMessages ? $0.tags.contains(.pinned) : $0.media.contains(where: { $0 is TelegramMediaImage || ($0 as? TelegramMediaFile)?.isVideo == true }) }
            var valid = Set<Int32>()
            let visible = scroll.bounds.insetBy(dx: 0, dy: -200)
            for (index, message) in messages.enumerated() {
                let rowHeight: CGFloat = key == .savedMessages ? 70 : width
                let frame: CGRect
                if key == .savedMessages { frame = CGRect(x: inset, y: y + CGFloat(index) * (rowHeight + 8), width: size.width - inset * 2, height: rowHeight) }
                else { frame = CGRect(x: inset + CGFloat(index % 3) * (width + 8), y: y + CGFloat(index / 3) * (width + 8), width: width, height: width) }
                guard visible.intersects(frame) else { continue }
                valid.insert(message.id.id)
                let button: LocalProfileMediaButton
                if let current = mediaButtons[message.id.id] { button = current }
                else {
                    button = LocalProfileMediaButton(); mediaButtons[message.id.id] = button; scroll.addSubview(button)
                    button.action = { [weak self] in guard let self, let parent = self.parentController else { return }; self.profile.action(parent, .openMessage(message.id.id)) }
                    if key == .media { button.setImage(self.thumbnail(message), for: .normal) }
                }
                button.frame = frame; button.layer.cornerRadius = key == .media ? 4 : 12; button.clipsToBounds = true
                button.backgroundColor = data.theme.list.itemBlocksBackgroundColor
                button.setTitleColor(data.theme.list.itemPrimaryTextColor, for: .normal)
                if key == .savedMessages { button.setTitle(message.text.isEmpty ? (ru ? "Вложение" : "Attachment") : message.text, for: .normal) }
            }
            for id in Array(mediaButtons.keys) where !valid.contains(id) { mediaButtons.removeValue(forKey: id)?.removeFromSuperview() }
            y += key == .savedMessages ? CGFloat(messages.count) * 78 : CGFloat((messages.count + 2) / 3) * (width + 8)
            empty.isHidden = !messages.isEmpty
            empty.text = key == .savedMessages ? (ru ? "Нет избранных сообщений" : "No saved messages") : (ru ? "Нет фотографий и видео" : "No photos or videos")
            if lastStatus != nil { lastStatus = nil; statusValue.set(.single(nil)) }
        }
        let contentSize = CGSize(width: size.width, height: max(size.height, y + bottom + 12))
        if scroll.contentSize != contentSize { scroll.contentSize = contentSize }
    }
    func displaySortMenu() {
        guard let (_, _, _, _, data) = params, let parentController else { return }
        let ru = data.strings.baseLanguageCode.hasPrefix("ru")
        let sheet = ActionSheetController(presentationData: data)
        sheet.setItemGroups([ActionSheetItemGroup(items: [
            ActionSheetButtonItem(title: ru ? "Порядок профиля" : "Profile Order", action: { [weak self, weak sheet] in self?.newestFirst = false; self?.layoutContents(); sheet?.dismissAnimated() }),
            ActionSheetButtonItem(title: ru ? "Сначала новые" : "Newest First", action: { [weak self, weak sheet] in self?.newestFirst = true; self?.layoutContents(); sheet?.dismissAnimated() })
        ]), ActionSheetItemGroup(items: [ActionSheetButtonItem(title: data.strings.Common_Cancel, action: { [weak sheet] in sheet?.dismissAnimated() })])])
        parentController.present(sheet, in: .window(.root))
    }
    private func thumbnail(_ message: Message) -> UIImage? {
        let resource = message.media.compactMap { ($0 as? TelegramMediaImage)?.representations.last?.resource ?? ($0 as? TelegramMediaFile)?.previewRepresentations.first?.resource }.first
        let path = (resource as? LocalFileReferenceMediaResource)?.localFilePath ?? resource.flatMap { context.account.postbox.mediaBox.completedResourcePath($0) }
        if let path, let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 360, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) { return UIImage(cgImage: image) }
        return UIImage(systemName: "play.rectangle.fill")
    }
    func scrollToTop() -> Bool { scroll.setContentOffset(.zero, animated: true); return true }
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { didScroll() }
    func transferVelocity(_ velocity: CGFloat) {}
    func cancelPreviewGestures() {}
    func findLoadedMessage(id: MessageId) -> Message? { profile.chat.flatMap { profile.store.messages($0).first { $0.id == id } } }
    func transitionNodeForGallery(messageId: MessageId, media: Media) -> (ASDisplayNode, CGRect, () -> (UIView?, UIView?))? { nil }
    func addToTransitionSurface(view: UIView) {}
    func updateHiddenMedia() {}
    func updateSelectedMessages(animated: Bool) {}
    func ensureMessageIsVisible(id: MessageId) {}
}
private final class LocalProfileMediaButton: UIButton {
    var action: (() -> Void)?
    init() { super.init(frame: .zero); addTarget(self, action: #selector(pressed), for: .touchUpInside); imageView?.contentMode = .scaleAspectFill; titleLabel?.font = UIFont.systemFont(ofSize: 15); titleLabel?.numberOfLines = 2 }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() {
        super.layoutSubviews()
        if image(for: .normal) != nil {
            imageView?.frame = bounds
            if contentVerticalAlignment == .bottom {
                titleLabel?.frame = CGRect(x: 4, y: max(0, bounds.height - 24), width: max(0, bounds.width - 8), height: 20)
                titleLabel?.textAlignment = .right
            }
        }
    }
    @objc private func pressed() { action?() }
}
