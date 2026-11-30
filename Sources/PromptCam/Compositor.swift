import AVFoundation
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers
import Vision

/// Cuts the person out of each camera frame and lays them over a photo or a looping video.
/// Used on the capture queue only, except `setBackground`, which is safe to call from anywhere.
nonisolated final class BackgroundCompositor: @unchecked Sendable {
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private let lock = NSLock()
    private var player: AVPlayer?
    private var output: AVPlayerItemVideoOutput?
    private var endObserver: NSObjectProtocol?
    private var lastBackground: CIImage?
    /// 0 = sharp, 1 = very blurry. Safe to change while running.
    nonisolated(unsafe) var blur: Double = 0
    /// Mirror the person in the footage, background untouched.
    nonisolated(unsafe) var flipPerson = false
    private var pool: CVPixelBufferPool?
    private var poolSize = CGSize.zero
    private let request: VNGeneratePersonSegmentationRequest = {
        let r = VNGeneratePersonSegmentationRequest()
        r.qualityLevel = .balanced
        r.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return r
    }()

    private var still: CIImage?

    static func isImage(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
    }

    /// Pass nil for no background.
    func setBackground(url: URL?) {
        lock.lock(); defer { lock.unlock() }
        player?.pause()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        player = nil
        output = nil
        lastBackground = nil
        still = nil
        guard let url else { return }
        if Self.isImage(url) {
            still = CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
            return
        }

        let item = AVPlayerItem(url: url)
        let out = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        item.add(out)
        let p = AVPlayer(playerItem: item)
        p.isMuted = true
        p.actionAtItemEnd = .none
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: nil
        ) { [weak p] _ in
            p?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            p?.play()
        }
        player = p
        output = out
        p.play()
    }

    /// Saves a camera frame as a PNG, untouched.
    func savePhoto(_ camera: CVPixelBuffer, to url: URL) -> Bool {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return false }
        return (try? ciContext.writePNGRepresentation(of: CIImage(cvPixelBuffer: camera), to: url,
                                                      format: .RGBA8, colorSpace: space)) != nil
    }

    /// Returns the camera frame with its background swapped, or the original if anything fails.
    func compose(_ camera: CVPixelBuffer) -> CVPixelBuffer {
        let size = CGSize(width: CVPixelBufferGetWidth(camera), height: CVPixelBufferGetHeight(camera))
        let cameraImage = CIImage(cvPixelBuffer: camera)

        // No background picked: it is your own room, blurred (portrait).
        let picked = currentBackground(fitting: size)
        var base = picked ?? cameraImage
        let amount = blur
        if amount > 0 {
            let sigma = amount * 30 * Double(size.width) / 1920
            base = base.clampedToExtent().applyingGaussianBlur(sigma: sigma)
                .cropped(to: CGRect(origin: .zero, size: size))
        }

        guard let mask = personMask(camera, size: size),
              let target = makeBuffer(size: size)
        else { return camera }

        // Flip only the person; the background stays as it is. Needs a separate background,
        // otherwise the live room (with you still in it) would show a second you.
        let flip = flipPerson && picked != nil
        let person = flip ? flipped(cameraImage, width: size.width) : cameraImage
        let personMask = flip ? flipped(mask, width: size.width) : mask

        let blend = CIFilter.blendWithMask()
        blend.inputImage = person
        blend.backgroundImage = base
        blend.maskImage = personMask
        guard let result = blend.outputImage else { return camera }
        ciContext.render(result, to: target)
        return target
    }

    private func flipped(_ image: CIImage, width: CGFloat) -> CIImage {
        image.transformed(by: CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -width, y: 0))
    }

    private func personMask(_ buffer: CVPixelBuffer, size: CGSize) -> CIImage? {
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, options: [:])
        guard (try? handler.perform([request])) != nil,
              let maskBuffer = request.results?.first?.pixelBuffer else { return nil }
        let mask = CIImage(cvPixelBuffer: maskBuffer)
        let sx = size.width / mask.extent.width
        let sy = size.height / mask.extent.height
        return mask.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
    }

    /// Latest background frame, scaled to fill the camera frame. Keeps the last one if no new frame is ready.
    private func currentBackground(fitting size: CGSize) -> CIImage? {
        lock.lock(); defer { lock.unlock() }
        if let still { return fill(still, to: size) }
        if let output {
            let time = output.itemTime(forHostTime: CACurrentMediaTime())
            if output.hasNewPixelBuffer(forItemTime: time),
               let pb = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
                lastBackground = fill(CIImage(cvPixelBuffer: pb), to: size)
            }
        }
        return lastBackground
    }

    private func fill(_ image: CIImage, to size: CGSize) -> CIImage {
        let scale = max(size.width / image.extent.width, size.height / image.extent.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let dx = (size.width - scaled.extent.width) / 2 - scaled.extent.minX
        let dy = (size.height - scaled.extent.height) / 2 - scaled.extent.minY
        return scaled.transformed(by: CGAffineTransform(translationX: dx, y: dy))
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    private func makeBuffer(size: CGSize) -> CVPixelBuffer? {
        if pool == nil || poolSize != size {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height),
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            ]
            var newPool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &newPool)
            pool = newPool
            poolSize = size
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        return buffer
    }
}

/// Writes the composed video and the mic to a .mov file.
nonisolated final class MovieWriter: @unchecked Sendable {
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let startLock = NSLock()
    private var _started = false
    private var started: Bool {
        get { startLock.lock(); defer { startLock.unlock() }; return _started }
        set { startLock.lock(); _started = newValue; startLock.unlock() }
    }
    let url: URL

    init?(url: URL, width: Int, height: Int) {
        self.url = url
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return nil }
        self.writer = writer
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: width * height * 6],
        ])
        videoInput.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ])
        audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: 48000,
            AVEncoderBitRateKey: 128_000,
        ])
        audioInput.expectsMediaDataInRealTime = true
        writer.add(videoInput)
        writer.add(audioInput)
        guard writer.startWriting() else { return nil }
    }

    // Sound is never thrown away: if the file is busy with video, it waits here and goes in next.
    private let audioLock = NSLock()
    private var pendingAudio: [CMSampleBuffer] = []
    /// Most audio chunks that ever waited at once. 0 means the file kept up all the way.
    private(set) var audioBacklogPeak = 0

    func appendVideo(_ buffer: CVPixelBuffer, at time: CMTime) {
        if !started {
            writer.startSession(atSourceTime: time)
            started = true
        }
        if videoInput.isReadyForMoreMediaData {
            adaptor.append(buffer, withPresentationTime: time)
        }
        drainAudio()
    }

    func appendAudio(_ sample: CMSampleBuffer) {
        guard started else { return }
        audioLock.lock()
        pendingAudio.append(sample)
        audioBacklogPeak = max(audioBacklogPeak, pendingAudio.count)
        audioLock.unlock()
        drainAudio()
    }

    private func drainAudio() {
        audioLock.lock(); defer { audioLock.unlock() }
        while !pendingAudio.isEmpty, audioInput.isReadyForMoreMediaData {
            audioInput.append(pendingAudio.removeFirst())
        }
    }

    func finish(_ done: @escaping @Sendable (Bool) -> Void) {
        // Let any waiting sound go in before closing (up to 5 s).
        for _ in 0..<500 {
            drainAudio()
            audioLock.lock(); let left = pendingAudio.count; audioLock.unlock()
            if left == 0 { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        videoInput.markAsFinished()
        audioInput.markAsFinished()
        let writer = self.writer
        writer.finishWriting { done(writer.status == .completed) }
    }
}

/// Live picture of the composed frames. Mirroring only affects what you see.
struct ComposedPreview: NSViewRepresentable {
    let model: CameraModel
    let mirrored: Bool

    func makeNSView(context: Context) -> ComposedView {
        let view = ComposedView()
        model.displayLayer = view.display
        view.mirrored = mirrored
        return view
    }

    func updateNSView(_ view: ComposedView, context: Context) {
        view.mirrored = mirrored
    }

    /// The picture sits on a sub-layer, so flipping it never disturbs the view's own layer.
    final class ComposedView: NSView {
        let display = AVSampleBufferDisplayLayer()
        var mirrored = false { didSet { applyMirror() } }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
            display.videoGravity = .resizeAspect
            layer?.addSublayer(display)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            display.frame = bounds
            applyMirror()
            CATransaction.commit()
        }

        private func applyMirror() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            display.transform = mirrored ? CATransform3DMakeScale(-1, 1, 1) : CATransform3DIdentity
            CATransaction.commit()
        }
    }
}
