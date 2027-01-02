import AVFoundation
import SwiftUI
import UIKit

final class StoryMovie: Identifiable {
    let url: URL
    init(url: URL) { self.url = url }
    deinit { try? FileManager.default.removeItem(at: url) }

    @MainActor
    static func make(_ card: TravelStoryCard, progress: (Int) -> Void) async throws -> StoryMovie {
        let movie = StoryMovie(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("FlightNudge-\(UUID().uuidString).mp4"))
        let writer = try AVAssetWriter(outputURL: movie.url, fileType: .mp4)
        let width = card.format.pixelWidth, height = card.format.pixelHeight
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height
        ])
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
        ])
        let failure = CocoaError(.fileWriteUnknown)
        guard writer.canAdd(input) else { throw failure }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? failure }
        writer.startSession(atSourceTime: .zero)
        defer { if writer.status == .writing { writer.cancelWriting() } }
        guard let pool = adapter.pixelBufferPool else { throw failure }
        for index in 0..<card.story.frames {
            try Task.checkCancellation()
            let deadline = ContinuousClock.now.advanced(by: .seconds(15))
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline else { throw writer.error ?? failure }
                try await Task.sleep(for: .milliseconds(8))
            }
            try autoreleasepool {
                var result: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &result) == kCVReturnSuccess,
                      let buffer = result else { throw failure }
                let renderer = ImageRenderer(content: card.frameAt(Double(index) / Double(card.story.frames - 1)))
                renderer.scale = 3
                guard let image = renderer.cgImage, CVPixelBufferLockBaseAddress(buffer, []) == 0 else { throw failure }
                do {
                    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
                    guard let canvas = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                        bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
                    else { throw failure }
                    canvas.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                }
                guard adapter.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: 24))
                else { throw writer.error ?? failure }
            }
            progress(index + 1)
            await Task.yield()
        }
        input.markAsFinished()
        await withCheckedContinuation { continuation in
            writer.finishWriting { continuation.resume() }
        }
        try Task.checkCancellation()
        guard writer.status == .completed else { throw writer.error ?? failure }
        return movie
    }
}

struct StoryMovieSheet: UIViewControllerRepresentable {
    let movie: StoryMovie
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [movie.url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
