import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import TelegramPresentationData

// Render the same profile action button used by PeerInfoScreen, with local actions.
public func localPeerInfoMoreButtonItem(presentationData: PresentationData, action: @escaping () -> Void) -> ListViewItem {
    return LocalPeerInfoMoreItem(presentationData: presentationData, action: action)
}
private final class LocalPeerInfoMoreItem: ListViewItem {
    let data: PresentationData
    let action: () -> Void
    init(presentationData: PresentationData, action: @escaping () -> Void) { self.data = presentationData; self.action = action }
    func nodeConfiguredForParams(async: @escaping (@escaping () -> Void) -> Void, params: ListViewItemLayoutParams, synchronousLoads: Bool, previousItem: ListViewItem?, nextItem: ListViewItem?, completion: @escaping (ListViewItemNode, @escaping () -> (Signal<Void, NoError>?, (ListViewItemApply) -> Void)) -> Void) {
        Queue.mainQueue().async {
            let node = LocalPeerInfoMoreNode()
            let layout = node.update(item: self, params: params)
            node.contentSize = layout.contentSize; node.insets = layout.insets
            completion(node, { (nil, { _ in }) })
        }
    }
    func updateNode(async: @escaping (@escaping () -> Void) -> Void, node: @escaping () -> ListViewItemNode, params: ListViewItemLayoutParams, previousItem: ListViewItem?, nextItem: ListViewItem?, animation: ListViewItemUpdateAnimation, completion: @escaping (ListViewItemNodeLayout, @escaping (ListViewItemApply) -> Void) -> Void) {
        Queue.mainQueue().async {
            guard let node = node() as? LocalPeerInfoMoreNode else { return }
            completion(node.update(item: self, params: params), { _ in })
        }
    }
}
private final class LocalPeerInfoMoreNode: ListViewItemNode {
    private var item: LocalPeerInfoMoreItem?
    private var button: PeerInfoHeaderButtonNode!
    init() {
        super.init(layerBacked: false)
        button = PeerInfoHeaderButtonNode(key: .more, action: { [weak self] _, _ in self?.item?.action() })
        addSubnode(button)
    }
    func update(item: LocalPeerInfoMoreItem, params: ListViewItemLayoutParams) -> ListViewItemNodeLayout {
        self.item = item
        let size = CGSize(width: 96, height: 80)
        button.frame = CGRect(x: (params.width - size.width) / 2.0, y: 4, width: size.width, height: size.height)
        button.update(size: size, text: item.data.strings.baseLanguageCode.hasPrefix("ru") ? "ещё" : "more", icon: .more, isActive: false, presentationData: item.data, backgroundColor: item.data.theme.list.itemBlocksBackgroundColor, foregroundColor: item.data.theme.list.itemAccentColor, fraction: 0.0, transition: .immediate)
        return ListViewItemNodeLayout(contentSize: CGSize(width: params.width, height: 88), insets: .zero)
    }
}
