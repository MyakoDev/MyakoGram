import UIKit
import Postbox
import Display
import SwiftSignalKit
import TelegramCore
import AccountContext

// Device-local visual override. No theme/wallpaper API calls or photo uploads.
// Use Telegram's native wallpaper so bubble backdrops and transitions agree.
func myakoGramSharedChatWallpaper(context: AccountContext, settings: MyakoGramAppearanceSettings, baseColor: UIColor) -> Signal<TelegramWallpaper?, NoError> {
    guard settings.useBackgroundInChats, settings.backgroundFile != nil else { return .single(nil) }
    let mediaBox = context.sharedContext.accountManager.mediaBox
    return Signal { subscriber in
        let task = MyakoGramBackgroundRenderer.shared.render(settings: settings, baseColor: baseColor) { result in
            guard let result, let image = result.image.cgImage else {
                subscriber.putNext(nil); subscriber.putCompletion(); return
            }
            let resource = LocalFileMediaResource(fileId: result.identifier)
            if mediaBox.completedResourcePath(resource) == nil {
                mediaBox.storeResourceData(resource.id, data: result.jpegData, synchronous: true)
            }
            guard mediaBox.completedResourcePath(resource) != nil else {
                subscriber.putNext(nil); subscriber.putCompletion(); return
            }
            let representation = TelegramMediaImageRepresentation(dimensions: PixelDimensions(width: Int32(image.width), height: Int32(image.height)), resource: resource, progressiveSizes: [], immediateThumbnailData: nil, hasVideo: false, isPersonal: false)
            subscriber.putNext(.image([representation], WallpaperSettings()))
            subscriber.putCompletion()
        }
        return ActionDisposable { task.cancel() }
    }
}
