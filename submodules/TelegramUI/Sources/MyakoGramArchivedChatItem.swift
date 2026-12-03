import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import TelegramCore
import Postbox
import TelegramPresentationData

// A read-only archive row, deliberately not a ChatMessageItem: reply, forward,
// reaction and selection gestures must never address a deleted server message.
final class MyakoGramArchivedChatItem: ListViewItem {
    let record: MyakoGramArchiveRecord
    let data: ChatPresentationData
    init(record: MyakoGramArchiveRecord, data: ChatPresentationData) { self.record = record; self.data = data }
    func nodeConfiguredForParams(async: @escaping (@escaping () -> Void) -> Void, params: ListViewItemLayoutParams, synchronousLoads: Bool, previousItem: ListViewItem?, nextItem: ListViewItem?, completion: @escaping (ListViewItemNode, @escaping () -> (Signal<Void, NoError>?, (ListViewItemApply) -> Void)) -> Void) {
        Queue.mainQueue().async {
            let node = MyakoGramArchivedChatNode()
            let layout = node.configure(item: self, params: params)
            node.contentSize = layout.contentSize; node.insets = layout.insets
            completion(node, { (nil, { _ in }) })
        }
    }
    func updateNode(async: @escaping (@escaping () -> Void) -> Void, node: @escaping () -> ListViewItemNode, params: ListViewItemLayoutParams, previousItem: ListViewItem?, nextItem: ListViewItem?, animation: ListViewItemUpdateAnimation, completion: @escaping (ListViewItemNodeLayout, @escaping (ListViewItemApply) -> Void) -> Void) {
        Queue.mainQueue().async {
            guard let node = node() as? MyakoGramArchivedChatNode else { return }
            completion(node.configure(item: self, params: params), { _ in })
        }
    }
}
private final class MyakoGramArchivedChatNode: ListViewItemNode {
    private let bubble = ASImageNode()
    private let label = TextNode()
    private let time = TextNode()
    private let deletionIcon = ASImageNode()
    private var item: MyakoGramArchivedChatItem?
    init() {
        super.init(layerBacked: false, rotated: true)
        self.transform = CATransform3DMakeRotation(CGFloat.pi, 0, 0, 1)
        self.label.isUserInteractionEnabled = false
        self.bubble.isUserInteractionEnabled = false
        self.time.isUserInteractionEnabled = false
        self.deletionIcon.isUserInteractionEnabled = false
        self.addSubnode(self.bubble); self.addSubnode(self.label)
        self.addSubnode(self.deletionIcon); self.addSubnode(self.time)
        self.canBeUsedAsScrollToItemAnchor = false
        self.isAccessibilityElement = true
        self.accessibilityTraits = .staticText
    }
    func configure(item: MyakoGramArchivedChatItem, params: ListViewItemLayoutParams) -> ListViewItemNodeLayout {
        self.item = item
        let ru = item.data.strings.primaryComponent.languageCode.lowercased().hasPrefix("ru")
        let formatter = DateFormatter(); formatter.setLocalizedDateFormatFromTemplate("jmm")
        let timestamp = formatter.string(from: Date(timeIntervalSince1970: Double(item.record.sentAt)))
        let showSender = PeerId(item.record.peerId).namespace != Namespaces.Peer.CloudUser
        let text = (showSender ? item.record.sender + "\n" : "") + (item.record.versions.last?.text ?? "")
        let theme = item.data.theme.theme
        let colors = theme.chat.message.incoming
        let textColor = colors.primaryTextColor.withAlphaComponent(0.72)
        let statusColor = colors.secondaryTextColor.withAlphaComponent(0.8)
        let width = max(40, min(params.width * 0.78, params.width - params.leftInset - params.rightInset - 56))
        let attributed = NSAttributedString(string: text, attributes: [.font: item.data.messageFont, .foregroundColor: textColor])
        let (layout, apply) = TextNode.asyncLayout(self.label)(TextNodeLayoutArguments(attributedString: attributed, backgroundColor: nil, maximumNumberOfLines: 0, truncationType: .end, constrainedSize: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude), alignment: .natural, cutout: nil, insets: .zero))
        _ = apply()
        let (timeLayout, timeApply) = TextNode.asyncLayout(self.time)(TextNodeLayoutArguments(attributedString: NSAttributedString(string: timestamp, attributes: [.font: UIFont.systemFont(ofSize: 11), .foregroundColor: statusColor]), backgroundColor: nil, maximumNumberOfLines: 1, truncationType: .end, constrainedSize: CGSize(width: width, height: 24), alignment: .natural, cutout: nil, insets: .zero))
        _ = timeApply()
        let iconSize: CGFloat = 11
        let statusWidth = iconSize + 4 + timeLayout.size.width
        let lastLine = layout.linesRects().last ?? .zero
        let inline = lastLine.width + 8 + statusWidth <= width
        let contentWidth = max(layout.size.width, inline ? lastLine.width + 8 + statusWidth : statusWidth)
        let statusY = inline ? max(0, layout.size.height - timeLayout.size.height) : layout.size.height + 3
        let height = max(layout.size.height, statusY + timeLayout.size.height)
        let frame = CGRect(x: params.leftInset + 8, y: 2, width: contentWidth + 26, height: height + 16)
        self.bubble.frame = frame
        let bubbleColors = colors.bubble.withWallpaper
        self.bubble.image = messageBubbleImage(maxCornerRadius: item.data.chatBubbleCorners.mainRadius, minCornerRadius: item.data.chatBubbleCorners.auxiliaryRadius, incoming: true, fillColor: bubbleColors.fill.first ?? theme.list.itemBlocksBackgroundColor, strokeColor: bubbleColors.stroke, neighbors: .none, theme: theme.chat, wallpaper: item.data.theme.wallpaper, knockout: false)
        self.bubble.alpha = 0.85
        let contentX = frame.minX + 15
        let contentY = frame.minY + 8
        self.label.frame = CGRect(x: contentX, y: contentY, width: layout.size.width, height: layout.size.height)
        let statusX = contentX + contentWidth - statusWidth
        self.deletionIcon.image = UIImage(systemName: "trash.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .regular))?.withTintColor(statusColor, renderingMode: .alwaysOriginal)
        self.deletionIcon.frame = CGRect(x: statusX, y: contentY + statusY + floor((timeLayout.size.height - iconSize) / 2), width: iconSize, height: iconSize)
        self.time.frame = CGRect(x: statusX + iconSize + 4, y: contentY + statusY, width: timeLayout.size.width, height: timeLayout.size.height)
        self.accessibilityLabel = text + ", " + (ru ? "Удалено, локальный архив, " : "Deleted, local archive, ") + timestamp
        return ListViewItemNodeLayout(contentSize: CGSize(width: params.width, height: frame.maxY + 4), insets: .zero)
    }
    override func layoutForParams(_ params: ListViewItemLayoutParams, item: ListViewItem, previousItem: ListViewItem?, nextItem: ListViewItem?) {
        guard let item = item as? MyakoGramArchivedChatItem else { return }
        let layout = self.configure(item: item, params: params)
        self.contentSize = layout.contentSize; self.insets = layout.insets
    }
}
