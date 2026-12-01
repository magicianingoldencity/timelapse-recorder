import AVFoundation
import CoreGraphics
import ImageIO

enum EncoderError: LocalizedError {
    case noFrames
    case writer(String)

    var errorDescription: String? {
        switch self {
        case .noFrames: return "No usable frames."
        case .writer(let message): return "Video encoding failed: \(message)"
        }
    }
}

/// Turns a folder of JPEG frames into an H.264 MP4, one image per video frame.
enum Encoder {
    /// Long edge cap keeps H.264 within hardware-encoder limits on large external displays.
    static let maxLongEdge = 3840

    static func frameFiles(in dir: URL) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension.lowercased() == "jpg" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Encodes every decodable JPEG in `dir` (sorted by name) at `fps`.
    /// Unreadable frames (e.g. half-written by a crash) are skipped. Returns frames written.
    @discardableResult
    static func encode(framesIn dir: URL, to output: URL, fps: Int32) throws -> Int {
        let files = frameFiles(in: dir)
        guard let first = files.lazy.compactMap(loadImage).first else { throw EncoderError.noFrames }
        let (width, height) = outputSize(for: first)

        try? FileManager.default.removeItem(at: output)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        // ~0.12 bit/pixel keeps on-screen text crisp; capped for sanity on huge displays.
        let bitrate = min(40_000_000, Int(Double(width * height) * Double(fps) * 0.12))
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: Int(fps) * 2,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        guard writer.canAdd(input) else { throw EncoderError.writer("cannot add video input") }
        writer.add(input)
        guard writer.startWriting() else {
            throw EncoderError.writer(writer.error?.localizedDescription ?? "startWriting failed")
        }
        writer.startSession(atSourceTime: .zero)

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        var written: Int64 = 0
        for file in files {
            try autoreleasepool {
                guard let image = loadImage(file) else { return }
                while !input.isReadyForMoreMediaData {
                    if writer.status == .failed {
                        throw EncoderError.writer(writer.error?.localizedDescription ?? "writer failed")
                    }
                    Thread.sleep(forTimeInterval: 0.002)
                }
                var pixelBuffer: CVPixelBuffer?
                guard let pool = adaptor.pixelBufferPool,
                      CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer) == kCVReturnSuccess,
                      let buffer = pixelBuffer
                else { throw EncoderError.writer("cannot allocate pixel buffer") }
                draw(image, into: buffer, colorSpace: colorSpace)
                guard adaptor.append(buffer, withPresentationTime: CMTime(value: written, timescale: fps)) else {
                    throw EncoderError.writer(writer.error?.localizedDescription ?? "append failed")
                }
                written += 1
            }
        }
        input.markAsFinished()
        // Give the last frame its full 1/fps duration.
        writer.endSession(atSourceTime: CMTime(value: written, timescale: fps))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else {
            throw EncoderError.writer(writer.error?.localizedDescription ?? "finishWriting failed")
        }
        return Int(written)
    }

    private static func loadImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(
            source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    private static func outputSize(for image: CGImage) -> (Int, Int) {
        var w = Double(image.width), h = Double(image.height)
        let longEdge = max(w, h)
        if longEdge > Double(maxLongEdge) {
            let s = Double(maxLongEdge) / longEdge
            w *= s
            h *= s
        }
        // H.264 requires even dimensions.
        return (max(2, Int(w) & ~1), max(2, Int(h) & ~1))
    }

    /// Aspect-fits the image onto black, so frames of a different size (resolution change,
    /// new main display mid-session) still line up with the first frame's video size.
    private static func draw(_ image: CGImage, into buffer: CVPixelBuffer, colorSpace: CGColorSpace) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        guard let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        let s = min(Double(w) / Double(image.width), Double(h) / Double(image.height))
        let dw = Double(image.width) * s, dh = Double(image.height) * s
        ctx.draw(image, in: CGRect(x: (Double(w) - dw) / 2, y: (Double(h) - dh) / 2, width: dw, height: dh))
    }
}
