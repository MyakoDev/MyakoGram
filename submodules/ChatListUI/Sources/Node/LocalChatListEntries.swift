import Foundation
import Postbox
import TelegramCore
import TelegramPresentationData
import AccountContext

func localChatListEntries(store: LocalDemoStore, chats: [LocalDemoChat], state: ChatListNodeState) -> [ChatListNodeEntry] {
    let ru = state.presentationData.strings.baseLanguageCode.hasPrefix("ru")
    return chats.map { chat in
        let peer = EnginePeer(store.localPeer(chat))
        var preview = chat
        preview.messages = Array(chat.visibleMessages.sorted { $0.date < $1.date }.suffix(1))
        if preview.messages.isEmpty {
            var message = LocalDemoMessage(); message.date = chat.createdAt ?? Date(timeIntervalSince1970: 0); message.localIndex = 0
            preview.messages = [message]
        }
        let messages = store.messages(preview, outgoingName: ru ? "Вы" : "You")
        let index = messages.last!.index
        let visible = chat.visibleMessages
        let incomingRead = visible.filter { !$0.outgoing && $0.read }.compactMap(\.localIndex).max() ?? 0
        let outgoingRead = visible.filter { $0.outgoing && $0.read }.compactMap(\.localIndex).max() ?? 0
        let known = visible.compactMap(\.localIndex).max() ?? 0
        let counters = EnginePeerReadCounters(state: CombinedPeerReadState(states: [(Namespaces.Message.Local, .idBased(maxIncomingReadId: incomingRead, maxOutgoingReadId: outgoingRead, maxKnownId: known, count: Int32(clamping: chat.unreadCount), markedUnread: false))]), isMuted: chat.muted == true)
        return .PeerEntry(ChatListNodeEntry.PeerEntryData(index: .chatList(EngineChatList.Item.Index.ChatList(pinningIndex: nil, messageIndex: index)), presentationData: state.presentationData, messages: messages.map(EngineMessage.init), readState: counters, isRemovedFromTotalUnreadCount: true, draftState: nil, mediaDraftContentType: nil, peer: EngineRenderedPeer(peerId: peer.id, peers: [peer.id: peer], associatedMedia: [:]), threadInfo: nil, presence: nil, hasUnseenMentions: false, hasUnseenReactions: false, hasUnseenPollVotes: false, editing: false, hasActiveRevealControls: false, selected: false, inputActivities: nil, promoInfo: nil, hasFailedMessages: false, isContact: chat.isContact == true, autoremoveTimeout: nil, forumTopicData: nil, topForumTopicItems: [], revealed: false, storyState: nil, requiresPremiumForMessaging: false, displayAsTopicList: false))
    }
}
