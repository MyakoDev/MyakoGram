import Foundation
import UIKit
import ImageIO
import Postbox
import SwiftSignalKit
import TelegramCore
import AccountContext
import TinyThumbnail

// Only an image representation is fetched. Original file/audio/video resources
// are deliberately absent from the returned media and its alternatives.
func localChatLightweightMedia(context: AccountContext, store: LocalDemoStore, media: Media, message: Message) -> Signal<(Media?, [String]), NoError> {
    let file = media as? TelegramMediaFile
    let image = media as? TelegramMediaImage
    let cover = file?.videoCover?.representations ?? []
    let representations = image?.representations ?? (cover.isEmpty ? (file?.previewRepresentations ?? []) : cover)
    let tiny = image?.immediateThumbnailData ?? file?.videoCover?.immediateThumbnailData ?? file?.immediateThumbnailData
    let fallback = tiny.flatMap { decodeTinyThumbnail(data: $0) }.flatMap { UIImage(data: $0) }
    let sorted = representations.sorted { $0.dimensions.width < $1.dimensions.width }
    let representation = sorted.first(where: { $0.dimensions.width >= 320 }) ?? sorted.last
    let preview: Signal<UIImage?, NoError>
    if let representation {
        preview = Signal { subscriber in
            var finished = false
            let done: (UIImage?) -> Void = { image in
                guard !finished else { return }; finished = true
                subscriber.putNext(image ?? fallback); subscriber.putCompletion()
            }
            let resource = representation.resource
            let fetch = (fetchedMediaResource(mediaBox: context.account.postbox.mediaBox, userLocation: .other, userContentType: .other, reference: .media(media: .message(message: MessageReference(message), media: media), resource: resource)) |> deliverOnMainQueue).start(error: { _ in done(fallback) })
            let data = (context.account.postbox.mediaBox.resourceData(resource) |> filter { $0.complete } |> take(1) |> deliverOnMainQueue).start(next: { value in
                let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: value.path) as CFURL, nil)
                let image = source.flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 640, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) }.map { UIImage(cgImage: $0) }
                done(image)
            })
            return ActionDisposable { fetch.dispose(); data.dispose() }
        } |> timeout(10, queue: .mainQueue(), alternate: .single(fallback))
    } else { preview = .single(fallback) }
    return preview |> deliverOnMainQueue |> mapToSignal { image -> Signal<(Media?, [String]), NoError> in
        guard let image, let cgImage = image.cgImage, let jpeg = image.jpegData(compressionQuality: 0.8) else { return .single((nil, [])) }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        var tokens: [String] = []
        let thumbnail: TelegramMediaImageRepresentation
        do {
            try jpeg.write(to: temporary, options: [.atomic, .completeFileProtection])
            defer { try? FileManager.default.removeItem(at: temporary) }
            let token = try store.importFile(temporary, ext: "jpg", reserve: true); tokens.append(token)
            let path = try store.file(token)
            thumbnail = TelegramMediaImageRepresentation(dimensions: PixelDimensions(width: Int32(cgImage.width), height: Int32(cgImage.height)), resource: LocalFileReferenceMediaResource(localFilePath: path.path, randomId: LocalDemoStore.resourceNumber(token)), progressiveSizes: [], immediateThumbnailData: nil, hasVideo: false, isPersonal: false)
        } catch { try? FileManager.default.removeItem(at: temporary); store.releaseFiles(tokens); return .single((nil, [])) }
        guard let file, file.isVideo else {
            let result = TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.LocalImage, id: LocalDemoStore.resourceNumber(tokens[0])), representations: [thumbnail], immediateThumbnailData: nil, reference: nil, partialReference: nil, flags: [])
            return .single((result, tokens))
        }
        let video = file.attributes.compactMap { attribute -> (Double, PixelDimensions, TelegramMediaVideoFlags)? in
            if case let .Video(duration, size, flags, _, _, _) = attribute { return (duration, size, flags) }; return nil
        }.first
        guard let video else { store.releaseFiles(tokens); return .single((nil, [])) }
        return Signal { subscriber in
            let cancelled = Atomic(value: false)
            let writer = LocalChatStillVideoWriter(completion: { url in
                guard !cancelled.with({ $0 }) else {
                    if let url { try? FileManager.default.removeItem(at: url) }
                    store.releaseFiles(tokens); return
                }
                guard let url else { store.releaseFiles(tokens); subscriber.putNext((nil, [])); subscriber.putCompletion(); return }
                defer { try? FileManager.default.removeItem(at: url) }
                do {
                    let token = try store.importFile(url, ext: "mp4", reserve: true); tokens.append(token)
                    let resource = LocalFileReferenceMediaResource(localFilePath: try store.file(token).path, randomId: LocalDemoStore.resourceNumber(token))
                    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
                    let result = TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.LocalFile, id: LocalDemoStore.resourceNumber(token)), partialReference: nil, resource: resource, previewRepresentations: [thumbnail], videoThumbnails: [], immediateThumbnailData: nil, mimeType: "video/mp4", size: size, attributes: [.FileName(fileName: "preview.mp4"), .Video(duration: video.0, size: video.1, flags: video.2, preloadSize: nil, coverTime: nil, videoCodec: "h264")], alternativeRepresentations: [])
                    subscriber.putNext((result, tokens)); subscriber.putCompletion()
                } catch { store.releaseFiles(tokens); subscriber.putNext((nil, [])); subscriber.putCompletion() }
            })
            writer.start(image: cgImage, duration: video.0)
            return ActionDisposable { _ = cancelled.swap(true); writer.cancel() }
        }
    }
}
