import Foundation
import Postbox
import SwiftSignalKit
import TelegramApi
import MtProtoKit

public enum LocalProfilePublicationsError: Error {
    case peerUnavailable
    case requestFailed(Int32)
}

public struct LocalProfilePublicationsPage {
    public let items: [Stories.Item]
    public let receivedCount: Int
    public let totalCount: Int
}

// A single read-only page of saved profile stories. This does not fetch active
// stories or albums and does not turn RPC failures into a successful empty page.
public func requestLocalProfilePublications(account: Account, peerId: PeerId) -> Signal<LocalProfilePublicationsPage, LocalProfilePublicationsError> {
    return account.postbox.transaction { transaction -> Api.InputPeer? in
        return transaction.getPeer(peerId).flatMap(apiInputPeer)
    }
    |> castError(LocalProfilePublicationsError.self)
    |> mapToSignal { inputPeer -> Signal<LocalProfilePublicationsPage, LocalProfilePublicationsError> in
        guard let inputPeer else { return .fail(.peerUnavailable) }
        return account.network.request(Api.functions.stories.getPinnedStories(peer: inputPeer, offsetId: 0, limit: 60), automaticFloodWait: false)
        |> mapError { error -> LocalProfilePublicationsError in .requestFailed(error.errorCode) }
        |> mapToSignal { result -> Signal<LocalProfilePublicationsPage, LocalProfilePublicationsError> in
            return account.postbox.transaction { transaction -> LocalProfilePublicationsPage in
                switch result {
                case let .stories(data):
                    updatePeers(transaction: transaction, accountPeerId: account.peerId, peers: AccumulatedPeers(transaction: transaction, chats: data.chats, users: data.users))
                    let items = data.stories.compactMap { story -> Stories.Item? in
                        guard let stored = Stories.StoredItem(apiStoryItem: story, peerId: peerId, transaction: transaction), case let .item(item) = stored else { return nil }
                        return item
                    }
                    return LocalProfilePublicationsPage(items: items, receivedCount: data.stories.count, totalCount: Int(data.count))
                }
            }
            |> castError(LocalProfilePublicationsError.self)
        }
    }
}
