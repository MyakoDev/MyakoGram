import Foundation
import UIKit
import Postbox
import SwiftSignalKit
import TelegramCore
import AccountContext

// Prefer a useful, modest-size avatar before retrying the smallest variant.
// Neither timeout nor a private/missing photo clears an existing local photo.
func localChatImportAvatar(context: AccountContext, user: TelegramUser) -> Signal<URL?, NoError> {
    guard let peer = PeerReference(user), !user.photo.isEmpty else { return .single(nil) }
    let sorted: [TelegramMediaImageRepresentation] = user.photo.sorted { $0.dimensions.width < $1.dimensions.width }
    let preferred: TelegramMediaImageRepresentation
    if let representation = sorted.first(where: { $0.dimensions.width >= 320 }) { preferred = representation }
    else if let representation = sorted.last { preferred = representation }
    else { return .single(nil) }
    var candidates: [TelegramMediaImageRepresentation] = [preferred]
    if let small = sorted.first, small.resource.id != preferred.resource.id { candidates.append(small) }
    func attempt(_ index: Int) -> Signal<URL?, NoError> {
        guard index < candidates.count else { return .single(nil) }
        let resource = candidates[index].resource
        let result = Signal<URL?, NoError> { subscriber in
            var finished = false
            let done: (URL?) -> Void = { url in
                guard !finished else { return }; finished = true
                subscriber.putNext(url); subscriber.putCompletion()
            }
            let fetch = (fetchedMediaResource(mediaBox: context.account.postbox.mediaBox, userLocation: .peer(user.id), userContentType: .avatar, reference: .avatar(peer: peer, resource: resource)) |> deliverOnMainQueue).start(error: { _ in done(nil) })
            let data = (context.account.postbox.mediaBox.resourceData(resource) |> filter { $0.complete } |> take(1) |> deliverOnMainQueue).start(next: { value in
                done(UIImage(contentsOfFile: value.path) == nil ? nil : URL(fileURLWithPath: value.path))
            })
            return ActionDisposable { fetch.dispose(); data.dispose() }
        }
        return result |> timeout(7, queue: .mainQueue(), alternate: Signal<URL?, NoError>.single(nil)) |> mapToSignal { (value: URL?) -> Signal<URL?, NoError> in
            if let value { return .single(value) }
            return attempt(index + 1)
        }
    }
    return attempt(0) |> deliverOnMainQueue
}
