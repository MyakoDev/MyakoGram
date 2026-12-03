import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import TelegramCore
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
    private let bubble = ASDisplayNode()
    private let label = TextNode()
    private var item: MyakoGramArchivedChatItem?
    init() {
        super.init(layerBacked: false, rotated: true)
        self.transform = CATransform3DMakeRotation(CGFloat.pi, 0, 0, 1)
        self.bubble.cornerRadius = 16
        self.label.isUserInteractionEnabled = false
        self.addSubnode(self.bubble); self.addSubnode(self.label)
        self.canBeUsedAsScrollToItemAnchor = false
        self.isAccessibilityElement = true
        self.accessibilityTraits = .staticText
    }
    func configure(item: MyakoGramArchivedChatItem, params: ListViewItemLayoutParams) -> ListViewItemNodeLayout {
        self.item = item
        let ru = item.data.strings.primaryComponent.languageCode.lowercased().hasPrefix("ru")
        let formatter = DateFormatter(); formatter.dateStyle = .short; formatter.timeStyle = .short
        let deleted = item.record.deletedAt.map { formatter.string(from: Date(timeIntervalSince1970: $0)) } ?? ""
        let title = (ru ? "Удалено · локальный архив" : "Deleted · local archive") + " · " + deleted
        let text = item.record.sender + "\n" + (item.record.versions.last?.text ?? "") + "\n" + title
        let color = item.data.theme.theme.list.itemPrimaryTextColor.withAlphaComponent(0.7)
        let attributed = NSMutableAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: 16), .foregroundColor: color])
        attributed.addAttributes([.font: UIFont.systemFont(ofSize: 12), .foregroundColor: color], range: (text as NSString).range(of: title, options: .backwards))
        let (layout, apply) = TextNode.asyncLayout(self.label)(TextNodeLayoutArguments(attributedString: attributed, backgroundColor: nil, maximumNumberOfLines: 0, truncationType: .end, constrainedSize: CGSize(width: max(40, params.width - params.leftInset - params.rightInset - 88), height: CGFloat.greatestFiniteMagnitude), alignment: .natural, cutout: nil, insets: .zero))
        _ = apply()
        let frame = CGRect(x: params.leftInset + 16, y: 4, width: layout.size.width + 24, height: layout.size.height + 20)
        self.bubble.frame = frame
        self.bubble.backgroundColor = item.data.theme.theme.list.itemBlocksBackgroundColor
        // The tint is contained in the archive bubble; normal messages stay intact.
        self.bubble.borderWidth = 0.5
        self.bubble.borderColor = UIColor.gray.withAlphaComponent(0.3).cgColor
        self.bubble.alpha = 0.82
        self.label.frame = CGRect(x: frame.minX + 12, y: frame.minY + 10, width: layout.size.width, height: layout.size.height)
        self.accessibilityLabel = text
        return ListViewItemNodeLayout(contentSize: CGSize(width: params.width, height: frame.maxY + 4), insets: .zero)
    }
    override func layoutForParams(_ params: ListViewItemLayoutParams, item: ListViewItem, previousItem: ListViewItem?, nextItem: ListViewItem?) {
        guard let item = item as? MyakoGramArchivedChatItem else { return }
        let layout = self.configure(item: item, params: params)
        self.contentSize = layout.contentSize; self.insets = layout.insets
    }
}
