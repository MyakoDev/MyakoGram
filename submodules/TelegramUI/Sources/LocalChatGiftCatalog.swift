import Foundation
import UIKit
import Display
import LegacyUI
import TelegramCore
import AccountContext
import TelegramPresentationData
import SwiftSignalKit
import ComponentFlow
import GiftItemComponent

// A read-only native gift grid. Selection creates only a local Codable snapshot.
func localChatPresentGiftCatalog(context: AccountContext, controller: ViewController, gifts: [LocalDemoGift], selected: @escaping (LocalDemoGift) -> Void) {
    let data = context.sharedContext.currentPresentationData.with { $0 }
    let form = LocalChatGiftCatalog(context: context, gifts: gifts, selected: selected)
    let legacy = LegacyController(presentation: .modal(animateIn: true), theme: data.theme)
    form.close = { [weak legacy] in legacy?.dismiss() }
    legacy.bind(controller: UINavigationController(rootViewController: form))
    controller.present(legacy, in: .window(.root))
}
private final class LocalChatGiftCatalog: UIViewController {
    var close: (() -> Void)?
    private let context: AccountContext
    private let gifts: [LocalDemoGift]
    private let selected: (LocalDemoGift) -> Void
    private var data: PresentationData
    private let scroll = UIScrollView()
    private var cards: [UUID: ComponentView<Empty>] = [:]
    private let disposable = MetaDisposable()
    private var didChoose = false
    init(context: AccountContext, gifts: [LocalDemoGift], selected: @escaping (LocalDemoGift) -> Void) {
        self.context = context; self.gifts = gifts; self.selected = selected
        self.data = context.sharedContext.currentPresentationData.with { $0 }
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { disposable.dispose() }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.addSubview(scroll)
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
        disposable.set((context.sharedContext.presentationData |> deliverOnMainQueue).start(next: { [weak self] data in
            guard let self else { return }
            self.data = data
            self.title = data.strings.baseLanguageCode.hasPrefix("ru") ? "Выбрать подарок" : "Choose Gift"
            self.overrideUserInterfaceStyle = data.theme.overallDarkAppearance ? .dark : .light
            self.view.backgroundColor = data.theme.list.blocksBackgroundColor
            self.navigationController?.navigationBar.tintColor = data.theme.list.itemAccentColor
            self.view.setNeedsLayout()
        }))
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scroll.frame = view.bounds
        let side = floor((view.bounds.width - 48) / 3)
        guard side > 0 else { return }
        var index = 0
        for gift in gifts {
            guard let value = try? JSONDecoder().decode(StarGift.self, from: gift.data) else { continue }
            let subject: GiftItemComponent.Subject
            switch value {
            case let .generic(value): subject = .starGift(gift: value, price: "")
            case let .unique(value): subject = .uniqueGift(gift: value, price: nil)
            }
            let card = cards[gift.id] ?? ComponentView<Empty>(); cards[gift.id] = card
            let size = card.update(transition: .immediate, component: AnyComponent(GiftItemComponent(context: context, style: .glass, theme: data.theme, strings: data.strings, subject: subject, mode: .profile, allowAnimations: false, action: { [weak self] in
                guard let self, !self.didChoose else { return }
                self.didChoose = true; self.close?(); self.selected(gift)
            })), environment: {}, containerSize: CGSize(width: side, height: side))
            if let view = card.view {
                if view.superview == nil { scroll.addSubview(view) }
                view.frame = CGRect(x: 16 + CGFloat(index % 3) * (side + 8), y: 12 + CGFloat(index / 3) * (side + 8), width: size.width, height: size.height)
            }
            index += 1
        }
        scroll.contentSize = CGSize(width: view.bounds.width, height: 24 + CGFloat((index + 2) / 3) * (side + 8))
    }
    @objc private func cancel() { close?() }
}
