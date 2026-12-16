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
import TelegramStringFormatting

func localProfilePanes(_ chat: LocalDemoChat) -> [PeerInfoPaneKey] {
    var panes: [PeerInfoPaneKey] = []
    if !(chat.publications ?? []).isEmpty { panes.append(.stories) }
    if !(chat.gifts ?? []).isEmpty { panes.append(.gifts) }
    panes += [.media, .savedMessages]
    let mainTab = chat.mainProfileTab.flatMap { TelegramProfileTab(rawValue: $0) }
    let preferred: PeerInfoPaneKey
    if let mainTab { preferred = PeerInfoPaneKey(tab: mainTab) }
    else { preferred = chat.publicationsFirst == false ? .gifts : .stories }
    if let index = panes.firstIndex(of: preferred), index != 0 {
        panes.remove(at: index); panes.insert(preferred, at: 0)
    }
    return panes
}

// Supplies the native Telegram profile with device-only data and device-only actions.
public final class LocalPeerInfoProfile {
    public enum Action { case edit, delete, contact, block, peerBlock, addGift, importHistory, mute, search, call, toggleEditing, openMessage(Int32), gift(UUID) }
    let store: LocalDemoStore
    let id: UUID
    private var snapshotSource: [LocalDemoGift]?
    private var snapshotCache: [UUID: (LocalDemoGift, ProfileGiftsContext.State.StarGift)] = [:]
    private(set) var pinnedGiftSnapshots: [ProfileGiftsContext.State.StarGift] = []
    let action: (ViewController, Action) -> Void
    var chat: LocalDemoChat? { store.chats.first { $0.id == id } }

    public init(store: LocalDemoStore, id: UUID, action: @escaping (ViewController, Action) -> Void) {
        self.store = store
        self.id = id
        self.action = action
    }

    func giftSender(_ gift: LocalDemoGift) -> EnginePeer? {
        guard let data = gift.senderData, let peer = PostboxDecoder(buffer: MemoryBuffer(data: data)).decodeRootObject() as? Peer else { return nil }
        return EnginePeer(peer)
    }
    func giftSnapshot(_ gift: LocalDemoGift) -> ProfileGiftsContext.State.StarGift? {
        if let cached = snapshotCache[gift.id], cached.0 == gift { return cached.1 }
        if let data = gift.profileData, let snapshot = try? JSONDecoder().decode(ProfileGiftsContext.State.StarGift.self, from: data) { snapshotCache[gift.id] = (gift, snapshot); return snapshot }
        guard let value = try? JSONDecoder().decode(StarGift.self, from: gift.data) else { return nil }
        return ProfileGiftsContext.State.StarGift(gift: value, reference: nil, fromPeer: nil, date: 0, text: nil, entities: nil, nameHidden: true, savedToProfile: true, pinnedToTop: false, convertStars: nil, canUpgrade: false, canExportDate: nil, upgradeStars: nil, transferStars: nil, canTransferDate: nil, canResaleDate: nil, collectionIds: nil, prepaidUpgradeHash: nil, upgradeSeparate: false, dropOriginalDetailsStars: nil, number: nil, isRefunded: false, canCraftAt: nil)
    }

    func screenData(context: AccountContext) -> Signal<PeerInfoScreenData, NoError> {
        return combineLatest(context.sharedContext.presentationData, store.updates)
        |> deliverOnMainQueue
        |> map { [self] presentationData, chats -> PeerInfoScreenData in
            var chat = chats.first { $0.id == self.id } ?? LocalDemoChat()
            chat.id = self.id
            if snapshotSource != chat.gifts {
                snapshotSource = chat.gifts
                let ids = Set((chat.gifts ?? []).map(\.id))
                snapshotCache = snapshotCache.filter { ids.contains($0.key) }
                pinnedGiftSnapshots = Array((chat.gifts ?? []).compactMap { giftSnapshot($0) }.filter { $0.pinnedToTop }.prefix(12))
            }
            let peer = self.store.localPeer(chat)
            let presence: TelegramUserPresence
            if chat.blockedByPeer == true { presence = TelegramUserPresence(status: .none, lastActivity: 0) }
            else if chat.online == true { presence = TelegramUserPresence(status: .present(until: Int32.max), lastActivity: 0) }
            else if let lastSeen = chat.lastSeen {
                let timestamp = Int32(clamping: Int64(lastSeen.timeIntervalSince1970))
                presence = TelegramUserPresence(status: .present(until: timestamp), lastActivity: timestamp)
            } else { presence = TelegramUserPresence(status: .recently(isHidden: false), lastActivity: 0) }
            var (text, isActivity) = stringAndActivityForUserPresence(strings: presentationData.strings, dateTimeFormat: presentationData.dateTimeFormat, presence: EnginePeer.Presence(presence), relativeTo: Int32(clamping: Int64(Date().timeIntervalSince1970)), expanded: true)
            if chat.blockedByPeer != true, chat.online != true, chat.lastSeen == nil, !chat.status.isEmpty { text = chat.status; isActivity = false }
            let panes = localProfilePanes(chat)
            let data = PeerInfoScreenData(
                peer: peer,
                chatPeer: peer,
                savedMessagesPeer: nil,
                cachedData: CachedUserData().withUpdatedAbout(chat.bio).withUpdatedIsBlocked(chat.blocked == true).withUpdatedBirthday(chat.birthdayData.flatMap { try? JSONDecoder().decode(TelegramBirthday.self, from: $0) }).withUpdatedSavedMusic(chat.profileMusicData.flatMap { PostboxDecoder(buffer: MemoryBuffer(data: $0)).decodeRootObject() as? TelegramMediaFile }),
                status: PeerInfoStatusData(text: text, isActivity: isActivity, key: nil),
                peerNotificationSettings: TelegramPeerNotificationSettings.defaultSettings.withUpdatedMuteState(chat.muted == true ? .muted(until: Int32.max) : .unmuted),
                threadNotificationSettings: nil,
                globalNotificationSettings: nil,
                isContact: chat.isContact == true,
                availablePanes: panes,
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
            data.localProfile = self
            return data
        }
        |> deliverOnMainQueue
    }
}

extension PeerInfoScreenNode {
    func displayLocalProfileMenu(sourceView: UIView, gesture: ContextGesture?) {
        guard let controller = self.controller, let local = controller.localProfile else { return }
        let ru = self.presentationData.strings.baseLanguageCode.hasPrefix("ru")
        let editingItems: [ContextMenuItem] = [
            .action(ContextMenuActionItem(text: ru ? "Импортировать переписку" : "Import Conversation", icon: { _ in nil }, action: { [weak controller] c, _ in
                c?.dismiss { if let controller { local.action(controller, .importHistory) } }
            })),
            .action(ContextMenuActionItem(text: ru ? "Редактировать профиль" : "Edit Profile", icon: { theme in
                generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Edit"), color: theme.contextMenu.primaryColor)
            }, action: { [weak controller] c, _ in
                c?.dismiss { if let controller { local.action(controller, .edit) } }
            })),
            .action(ContextMenuActionItem(text: ru ? "Добавить подарок" : "Add Gift", icon: { theme in
                generateTintedImage(image: UIImage(bundleImageName: "Peer Info/Gifts/AddGift"), color: theme.contextMenu.primaryColor)
            }, action: { [weak controller] c, _ in
                c?.dismiss { if let controller { local.action(controller, .addGift) } }
            })),
            .action(ContextMenuActionItem(text: local.chat?.blockedByPeer == true ? (ru ? "Разблокировать меня" : "Unblock Me") : (ru ? "Блокировка со стороны собеседника" : "Blocked by Other Person"), icon: { theme in
                generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Timer"), color: theme.contextMenu.primaryColor)
            }, action: { [weak controller] c, _ in
                c?.dismiss { if let controller { local.action(controller, .peerBlock) } }
            })),
            .action(ContextMenuActionItem(text: ru ? "Удалить переписку" : "Delete Chat", textColor: .destructive, icon: { theme in
                generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Delete"), color: theme.contextMenu.destructiveColor)
            }, action: { [weak controller] c, _ in
                c?.dismiss { if let controller { local.action(controller, .delete) } }
            }))
        ]
        var items: [ContextMenuItem] = local.chat?.editingHidden == true ? [] : editingItems
        items.insert(.action(ContextMenuActionItem(text: local.chat?.editingHidden == true ? (ru ? "Показать режим редактирования" : "Show Editing Mode") : (ru ? "Скрыть режим редактирования" : "Hide Editing Mode"), icon: { _ in return nil }, action: { [weak controller] c, _ in
            c?.dismiss { if let controller { local.action(controller, .toggleEditing) } }
        })), at: 0)
        let menu = makeContextController(presentationData: self.presentationData, source: .reference(PeerInfoContextReferenceContentSource(controller: controller, sourceView: sourceView)), items: .single(ContextController.Items(content: .list(items))), gesture: gesture)
        controller.presentInGlobalOverlay(menu)
    }
}
