import Foundation
import UIKit
import Display
import AsyncDisplayKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import ComponentFlow
import GiftItemComponent

// Native gift cards, with no server-owned gift context or transfer/purchase actions.
final class LocalPeerInfoGiftsItem: PeerInfoScreenItem {
    let id: AnyHashable = "local-gifts"
    let gifts: [LocalDemoGift]
    let action: (UUID) -> Void
    init(gifts: [LocalDemoGift], action: @escaping (UUID) -> Void) { self.gifts = gifts; self.action = action }
    func node() -> PeerInfoScreenItemNode { LocalPeerInfoGiftsNode() }
}
private final class LocalPeerInfoGiftsNode: PeerInfoScreenItemNode {
    private var cards: [UUID: ComponentView<Empty>] = [:]
    override func update(context: AccountContext, width: CGFloat, safeInsets: UIEdgeInsets, presentationData: PresentationData, item: PeerInfoScreenItem, topItem: PeerInfoScreenItem?, bottomItem: PeerInfoScreenItem?, hasCorners: Bool, transition: ContainedViewLayoutTransition) -> CGFloat {
        guard let item = item as? LocalPeerInfoGiftsItem else { return 0 }
        let inset = safeInsets.left + 10
        let side = floor((width - inset * 2 - 16) / 3)
        var index = 0
        var valid = Set<UUID>()
        for gift in item.gifts {
            guard let value = try? JSONDecoder().decode(StarGift.self, from: gift.data) else { continue }
            let subject: GiftItemComponent.Subject
            switch value {
            case let .generic(value): subject = .starGift(gift: value, price: "")
            case let .unique(value): subject = .uniqueGift(gift: value, price: nil)
            }
            valid.insert(gift.id)
            let card = cards[gift.id] ?? ComponentView<Empty>()
            cards[gift.id] = card
            let size = card.update(transition: .immediate, component: AnyComponent(GiftItemComponent(context: context, style: .glass, theme: presentationData.theme, strings: presentationData.strings, subject: subject, mode: .profile, allowAnimations: false, action: { item.action(gift.id) })), environment: {}, containerSize: CGSize(width: side, height: side))
            if let view = card.view {
                if view.superview == nil { self.view.addSubview(view) }
                view.frame = CGRect(x: inset + CGFloat(index % 3) * (side + 8), y: 8 + CGFloat(index / 3) * (side + 8), width: size.width, height: size.height)
            }
            index += 1
        }
        for id in Array(cards.keys) where !valid.contains(id) { cards.removeValue(forKey: id)?.view?.removeFromSuperview() }
        return 16 + CGFloat((index + 2) / 3) * (side + 8)
    }
}
