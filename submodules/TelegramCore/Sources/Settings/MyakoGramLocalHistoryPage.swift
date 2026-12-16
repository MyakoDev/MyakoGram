import Foundation
import Postbox
import TelegramApi
import SwiftSignalKit

public enum LocalHistoryPageError: Error { case unavailable }
public struct LocalHistoryPage {
    public let messages: [Message]
    public let nextOffset: Int32?
    public let total: Int
}

// Read-only snapshot. Does not insert cloud messages into the local chat, mark
// history read, send typing, or enqueue any Telegram message.
public func localHistoryPage(account: Account, peerId: PeerId, offset: Int32) -> Signal<LocalHistoryPage, LocalHistoryPageError> {
    return account.postbox.transaction { transaction -> [PeerId: Peer] in
        var peers: [PeerId: Peer] = [:]
        peers[peerId] = transaction.getPeer(peerId)
        peers[account.peerId] = transaction.getPeer(account.peerId)
        return peers
    }
    |> castError(LocalHistoryPageError.self)
    |> mapToSignal { peers -> Signal<LocalHistoryPage, LocalHistoryPageError> in
        guard peerId.namespace == Namespaces.Peer.CloudUser, let peer = peers[peerId] as? TelegramUser, let input = apiInputPeer(peer) else { return .fail(.unavailable) }
        return account.network.request(Api.functions.messages.getHistory(peer: input, offsetId: offset, offsetDate: 0, addOffset: 0, limit: 100, maxId: 0, minId: 0, hash: 0))
        |> mapError { _ in LocalHistoryPageError.unavailable }
        |> map { response -> LocalHistoryPage in
            let apiMessages: [Api.Message]
            let users: [Api.User]
            let total: Int
            switch response {
            case let .messages(data): apiMessages = data.messages; users = data.users; total = data.messages.count
            case let .messagesSlice(data): apiMessages = data.messages; users = data.users; total = Int(data.count)
            case let .channelMessages(data): apiMessages = data.messages; users = data.users; total = Int(data.count)
            case .messagesNotModified: apiMessages = []; users = []; total = 0
            }
            var peers = peers
            for user in users { let peer = TelegramUser(user: user); peers[peer.id] = peer }
            let stored = apiMessages.compactMap { StoreMessage(apiMessage: $0, accountPeerId: account.peerId, peerIsForum: false) }
            let ids = stored.compactMap { message -> Int32? in if case let .Id(id) = message.id { return id.id }; return nil }
            return LocalHistoryPage(messages: stored.compactMap { locallyRenderedMessage(message: $0, peers: peers) }, nextOffset: ids.min(), total: total)
        }
        |> timeout(30, queue: .concurrentDefaultQueue(), alternate: .fail(.unavailable))
    }
}
