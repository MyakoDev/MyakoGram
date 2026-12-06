import Foundation
import Postbox
import TelegramCore
import TelegramPresentationData
import AccountContext

func localChatListEntries(store: LocalDemoStore, chats: [LocalDemoChat], state: ChatListNodeState) -> [ChatListNodeEntry] {
    let ru = state.presentationData.strings.baseLanguageCode.hasPrefix("ru")
    return chats.map { chat in
        let marker = ru ? "Локальный чат" : "Local Chat"
        var listProfile = chat
        listProfile.lastName = [chat.lastName, "· " + marker].filter { !$0.isEmpty }.joined(separator: " ")
        let peer = EnginePeer(store.localPeer(listProfile))
        var preview = chat
        preview.messages = Array(chat.messages.sorted { $0.date < $1.date }.suffix(1))
        if preview.messages.isEmpty {
            var message = LocalDemoMessage(); message.date = chat.createdAt ?? Date(timeIntervalSince1970: 0); message.localIndex = 0
            preview.messages = [message]
        }
        preview.messages[0].text = marker + (preview.messages[0].text.isEmpty ? "" : " · " + preview.messages[0].text)
        let messages = store.messages(preview, outgoingName: ru ? "Вы" : "You")
        let index = messages.last!.index
        return .PeerEntry(ChatListNodeEntry.PeerEntryData(index: .chatList(EngineChatList.Item.Index.ChatList(pinningIndex: nil, messageIndex: index)), presentationData: state.presentationData, messages: messages.map(EngineMessage.init), readState: nil, isRemovedFromTotalUnreadCount: true, draftState: nil, mediaDraftContentType: nil, peer: EngineRenderedPeer(peerId: peer.id, peers: [peer.id: peer], associatedMedia: [:]), threadInfo: nil, presence: nil, hasUnseenMentions: false, hasUnseenReactions: false, hasUnseenPollVotes: false, editing: false, hasActiveRevealControls: false, selected: false, inputActivities: nil, promoInfo: nil, hasFailedMessages: false, isContact: false, autoremoveTimeout: nil, forumTopicData: nil, topForumTopicItems: [], revealed: false, storyState: nil, requiresPremiumForMessaging: false, displayAsTopicList: false))
    }
}
