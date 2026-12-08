import Foundation
import UIKit
import Display
import SwiftSignalKit
import Postbox
import TelegramCore
import AccountContext
import TelegramPresentationData
import ContextUI
import PeerInfoPaneNode

// Supplies the native Telegram profile with device-only data and device-only actions.
public final class LocalPeerInfoProfile {
    public enum Action { case edit, delete, contact, block, addGift, gift(UUID) }
    let store: LocalDemoStore
    let id: UUID
    let action: (ViewController, Action) -> Void
    var chat: LocalDemoChat? { store.chats.first { $0.id == id } }

    public init(store: LocalDemoStore, id: UUID, action: @escaping (ViewController, Action) -> Void) {
        self.store = store
        self.id = id
        self.action = action
    }

    func screenData(context: AccountContext) -> Signal<PeerInfoScreenData, NoError> {
        return combineLatest(context.sharedContext.presentationData, store.updates)
        |> map { [self] presentationData, chats -> PeerInfoScreenData in
            var chat = chats.first { $0.id == self.id } ?? LocalDemoChat()
            chat.id = self.id
            let peer = self.store.localPeer(chat)
            let ru = presentationData.strings.baseLanguageCode.hasPrefix("ru")
            let status: String
            if chat.online == true {
                status = ru ? "в сети" : "online"
            } else if let lastSeen = chat.lastSeen {
                status = DateFormatter.localizedString(from: lastSeen, dateStyle: .short, timeStyle: .short)
            } else {
                status = chat.status
            }
            let text = status
            return PeerInfoScreenData(
                peer: peer,
                chatPeer: peer,
                savedMessagesPeer: nil,
                cachedData: CachedUserData().withUpdatedAbout(chat.bio).withUpdatedIsBlocked(chat.blocked == true),
                status: PeerInfoStatusData(text: text, isActivity: chat.online == true, key: nil),
                peerNotificationSettings: nil,
                threadNotificationSettings: nil,
                globalNotificationSettings: nil,
                isContact: chat.isContact == true,
                availablePanes: [],
                groupsInCommon: nil,
                linkedDiscussionPeer: nil,
                linkedMonoforumPeer: nil,
                members: nil,
                storyListContext: nil,
                storyArchiveListContext: nil,
                botPreviewStoryListContext: nil,
                encryptionKeyFingerprint: nil,
                globalSettings: nil,
                invitations: nil,
                requests: nil,
                requestsContext: nil,
                threadData: nil,
                appConfiguration: nil,
                isPowerSavingEnabled: nil,
                accountIsPremium: false,
                hasSavedMessageTags: false,
                hasBotPreviewItems: false,
                isPremiumRequiredForStoryPosting: false,
                personalChannel: nil,
                starsState: nil,
                tonState: nil,
                starsRevenueStatsState: nil,
                starsRevenueStatsContext: nil,
                revenueStatsState: nil,
                revenueStatsContext: nil,
                profileGiftsContext: nil,
                profileGiftsCollectionsContext: nil,
                premiumGiftOptions: [],
                webAppPermissions: nil,
                savedMusicContext: nil,
                savedMusicState: nil,
                managedByBot: nil
            )
        }
        |> deliverOnMainQueue
    }
}

extension PeerInfoScreenNode {
    func displayLocalProfileMenu(sourceView: UIView, gesture: ContextGesture?) {
        guard let controller = self.controller, let local = controller.localProfile else { return }
        let ru = self.presentationData.strings.baseLanguageCode.hasPrefix("ru")
        let items: [ContextMenuItem] = [
            .action(ContextMenuActionItem(text: ru ? "Редактировать профиль" : "Edit Profile", icon: { theme in
                generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Edit"), color: theme.contextMenu.primaryColor)
            }, action: { [weak controller] c, _ in
                c?.dismiss { if let controller { local.action(controller, .edit) } }
            })),
            .action(ContextMenuActionItem(text: ru ? "Удалить переписку" : "Delete Chat", textColor: .destructive, icon: { theme in
                generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Delete"), color: theme.contextMenu.destructiveColor)
            }, action: { [weak controller] c, _ in
                c?.dismiss { if let controller { local.action(controller, .delete) } }
            }))
        ]
        let menu = makeContextController(presentationData: self.presentationData, source: .reference(PeerInfoContextReferenceContentSource(controller: controller, sourceView: sourceView)), items: .single(ContextController.Items(content: .list(items))), gesture: gesture)
        controller.presentInGlobalOverlay(menu)
    }
}
