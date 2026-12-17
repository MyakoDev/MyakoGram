import Foundation
import CoreGraphics
import AVFoundation
import CoreVideo

// Two identical encoded samples hold one downloaded picture for the original
// duration. This is a valid, tiny local MP4, never a JPEG disguised as a video.
// Mutable encoder state is confined to queue; callbacks are delivered on main.
final class LocalChatStillVideoWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "MyakoGram.StillVideo", qos: .utility)
    private let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
    private var writer: AVAssetWriter?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var input: AVAssetWriterInput?
    private var pixelBuffer: CVPixelBuffer?
    private var sampleCount = 0
    private var finished = false
    private let completion: (URL?) -> Void
    init(completion: @escaping (URL?) -> Void) { self.completion = completion }
    deinit { try? FileManager.default.removeItem(at: output) }
    func cancel() {
        queue.async {
            guard !self.finished else { return }
            self.writer?.cancelWriting(); self.finish(nil)
        }
    }
    private func finish(_ url: URL?) {
        guard !finished else { return }; finished = true
        adaptor = nil; writer = nil; input = nil; pixelBuffer = nil
        DispatchQueue.main.async { self.completion(url) }
    }
    func start(image: CGImage, duration: Double) {
        queue.async {
            guard !self.finished, duration.isFinite, duration > 0, duration <= 86400 else { self.finish(nil); return }
            let scale = min(1, 256 / Double(max(image.width, image.height)))
            let width = max(2, Int(Double(image.width) * scale) / 2 * 2)
            let height = max(2, Int(Double(image.height) * scale) / 2 * 2)
            do {
                let writer = try AVAssetWriter(outputURL: self.output, fileType: .mp4)
                self.writer = writer
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
                self.input = input
                input.expectsMediaDataInRealTime = false
                let attributes: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height, kCVPixelBufferCGImageCompatibilityKey as String: true, kCVPixelBufferCGBitmapContextCompatibilityKey as String: true]
                let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attributes)
                self.adaptor = adaptor
                guard writer.canAdd(input) else { self.finish(nil); return }
                writer.add(input)
                guard writer.startWriting() else { self.finish(nil); return }
                writer.startSession(atSourceTime: .zero)
                var optionalBuffer: CVPixelBuffer?
                guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &optionalBuffer) == kCVReturnSuccess, let buffer = optionalBuffer else { writer.cancelWriting(); self.finish(nil); return }
                self.pixelBuffer = buffer
                CVPixelBufferLockBaseAddress(buffer, [])
                let bitmap = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
                guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmap) else {
                    CVPixelBufferUnlockBaseAddress(buffer, []); writer.cancelWriting(); self.finish(nil); return
                }
                let frameBounds = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
                context.setFillColor(CGColor(gray: 0, alpha: 1)); context.fill(frameBounds)
                context.draw(image, in: frameBounds)
                CVPixelBufferUnlockBaseAddress(buffer, [])
                let end = CMTime(seconds: max(0.08, duration), preferredTimescale: 600)
                let last = CMTimeSubtract(end, CMTime(value: 1, timescale: 30))
                input.requestMediaDataWhenReady(on: self.queue) { [weak self] in
                    guard let self, let input = self.input, let writer = self.writer, let adaptor = self.adaptor, let buffer = self.pixelBuffer, !self.finished, self.sampleCount < 2 else { return }
                    while input.isReadyForMoreMediaData && self.sampleCount < 2 {
                        guard adaptor.append(buffer, withPresentationTime: self.sampleCount == 0 ? .zero : last) else { writer.cancelWriting(); self.finish(nil); return }
                        self.sampleCount += 1
                    }
                    if self.sampleCount == 2 {
                        input.markAsFinished(); writer.endSession(atSourceTime: end)
                        writer.finishWriting { [weak self] in
                            guard let self else { return }
                            self.queue.async { self.finish(self.writer?.status == .completed ? self.output : nil) }
                        }
                    }
                }
                self.queue.asyncAfter(deadline: .now() + 10) { [weak self] in
                    guard let self, !self.finished else { return }; self.writer?.cancelWriting(); self.finish(nil)
                }
            } catch { self.finish(nil) }
        }
    }
}
