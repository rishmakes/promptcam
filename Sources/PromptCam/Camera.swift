import AVFoundation
import AppKit
import SwiftUI

/// Owns the capture session and the movie file recording.
@Observable
final class CameraModel: NSObject, AVCaptureFileOutputRecordingDelegate,
                         AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    @ObservationIgnored let session = AVCaptureSession()
    @ObservationIgnored private let movie = AVCaptureMovieFileOutput()
    @ObservationIgnored private let queue = DispatchQueue(label: "promptcam.session")

    // Video-background mode: frames come to us, we composite and write them ourselves.
    @ObservationIgnored private let videoData = AVCaptureVideoDataOutput()
    @ObservationIgnored private let audioData = AVCaptureAudioDataOutput()
    @ObservationIgnored private let frameQueue = DispatchQueue(label: "promptcam.frames")
    /// Sound gets its own queue so a slow video frame can never make it drop audio.
    @ObservationIgnored private let audioQueue = DispatchQueue(label: "promptcam.audio", qos: .userInteractive)
    @ObservationIgnored private let compositor = BackgroundCompositor()
    @ObservationIgnored nonisolated(unsafe) private var writer: MovieWriter?
    @ObservationIgnored nonisolated(unsafe) private var wantsWriter: URL?
    @ObservationIgnored nonisolated(unsafe) var displayLayer: AVSampleBufferDisplayLayer?
    var backgroundActive = false
    /// True while an empty-room photo is being taken (needs our own frame pipeline).
    @ObservationIgnored var snapping = false
    @ObservationIgnored nonisolated(unsafe) private var wantsPhoto: (url: URL, done: @Sendable (Bool) -> Void)?

    var cameras: [AVCaptureDevice] = []
    var mics: [AVCaptureDevice] = []
    var isRecording = false
    var recordingStart: Date?
    var lastFile: URL?
    var status = ""
    var cameraAllowed = true

    func start(settings: Settings) async {
        let video = await AVCaptureDevice.requestAccess(for: .video)
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        cameraAllowed = video
        guard video else {
            status = "Camera access is off. Allow it in System Settings > Privacy & Security > Camera."
            return
        }
        refreshDevices()
        configure(settings: settings)
    }

    func refreshDevices() {
        cameras = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video, position: .unspecified).devices
        mics = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio, position: .unspecified).devices
    }

    /// (Re)build the session inputs and quality from the current settings.
    func configure(settings: Settings) {
        guard cameraAllowed, !isRecording else { return }
        let cam = cameras.first { $0.uniqueID == settings.cameraID } ?? AVCaptureDevice.default(for: .video)
        let mic = mics.first { $0.uniqueID == settings.micID } ?? AVCaptureDevice.default(for: .audio)
        let preset: AVCaptureSession.Preset = switch settings.quality {
        case "4K": .hd4K3840x2160
        case "720p": .hd1280x720
        default: .hd1920x1080
        }
        // Our own picture pipeline runs when there is a background behind you or any blur.
        let useBackground = settings.needsPipeline || snapping
        backgroundActive = useBackground
        applyLook(settings)
        let session = self.session
        let movie = self.movie
        let videoData = self.videoData
        let audioData = self.audioData
        let frameQueue = self.frameQueue
        let audioQueue = self.audioQueue
        queue.async {
            session.beginConfiguration()
            for input in session.inputs { session.removeInput(input) }
            if let cam, let input = try? AVCaptureDeviceInput(device: cam), session.canAddInput(input) {
                session.addInput(input)
            }
            if let mic, let input = try? AVCaptureDeviceInput(device: mic), session.canAddInput(input) {
                session.addInput(input)
            }
            session.sessionPreset = session.canSetSessionPreset(preset) ? preset : .high
            for output in session.outputs { session.removeOutput(output) }
            if useBackground {
                videoData.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                videoData.alwaysDiscardsLateVideoFrames = true
                videoData.setSampleBufferDelegate(self, queue: frameQueue)
                audioData.setSampleBufferDelegate(self, queue: audioQueue)
                if session.canAddOutput(videoData) { session.addOutput(videoData) }
                if session.canAddOutput(audioData) { session.addOutput(audioData) }
            } else if session.canAddOutput(movie) {
                session.addOutput(movie)
            }
            session.commitConfiguration()
            if !session.isRunning { session.startRunning() }
        }
    }

    private func applyLook(_ settings: Settings) {
        compositor.blur = settings.backgroundBlur
        compositor.flipPerson = settings.flipMe
        compositor.setBackground(url: settings.hasBackground ? URL(fileURLWithPath: settings.backgroundPath) : nil)
    }

    /// Another background was picked. Only rebuilds the session when the pipeline turns on or off.
    func backgroundChanged(settings: Settings) {
        applyLook(settings)
        if (settings.needsPipeline || snapping) != backgroundActive { configure(settings: settings) }
    }

    /// Save the next raw camera frame. Only works while our pipeline is running.
    func takePhoto(to url: URL, done: @escaping @Sendable (Bool) -> Void) {
        frameQueue.async { self.wantsPhoto = (url, done) }
    }

    // MARK: video-background frames (runs on frameQueue)

    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                                   from connection: AVCaptureConnection) {
        if output is AVCaptureAudioDataOutput {
            writer?.appendAudio(sampleBuffer)
            return
        }
        guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if let photo = wantsPhoto {
            wantsPhoto = nil
            photo.done(compositor.savePhoto(pixels, to: photo.url))
        }
        let composed = compositor.compose(pixels)
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        // Start the file on the first frame after Record.
        if let url = wantsWriter {
            wantsWriter = nil
            writer = MovieWriter(url: url,
                                 width: CVPixelBufferGetWidth(composed),
                                 height: CVPixelBufferGetHeight(composed))
            if writer == nil {
                Task { @MainActor in self.isRecording = false; self.status = "Could not start the file." }
            }
        }
        writer?.appendVideo(composed, at: time)

        // Show it.
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: composed,
                                                     formatDescriptionOut: &format)
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var shown: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: composed,
                                                 formatDescription: format, sampleTiming: &timing,
                                                 sampleBufferOut: &shown)
        guard let shown else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(shown, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        displayLayer?.sampleBufferRenderer.enqueue(shown)
    }

    /// Blur slider moved. Only rebuilds the session when the blur turns on or off.
    func blurChanged(settings: Settings) {
        compositor.blur = settings.backgroundBlur
        compositor.flipPerson = settings.flipMe
        if (settings.needsPipeline || snapping) != backgroundActive { configure(settings: settings) }
    }

    func startRecording(to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = nextTakeURL(in: folder)
        isRecording = true
        recordingStart = Date()
        status = "Recording \(url.lastPathComponent)"
        if backgroundActive {
            frameQueue.async { self.wantsWriter = url }
            return
        }
        let movie = self.movie
        queue.async { movie.startRecording(to: url, recordingDelegate: self) }
    }

    func stopRecording() {
        if backgroundActive {
            frameQueue.async {
                guard let w = self.writer else { return }
                self.writer = nil
                w.finish { ok in
                    let backlog = w.audioBacklogPeak
                    Task { @MainActor in
                        self.isRecording = false
                        self.recordingStart = nil
                        if ok {
                            self.lastFile = w.url
                            self.status = "Saved \(w.url.lastPathComponent) (audio backlog \(backlog))"
                        } else {
                            self.status = "Recording failed."
                        }
                    }
                }
            }
            return
        }
        let movie = self.movie
        queue.async { movie.stopRecording() }
    }

    /// take-001.mov, take-002.mov, ... never overwrites.
    private func nextTakeURL(in folder: URL) -> URL {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let highest = names.compactMap { name -> Int? in
            guard name.hasPrefix("take-"), let n = Int(name.dropFirst(5).prefix(3)) else { return nil }
            return n
        }.max() ?? 0
        return folder.appendingPathComponent(String(format: "take-%03d.mov", highest + 1))
    }

    nonisolated func fileOutput(_ output: AVCaptureFileOutput,
                                didFinishRecordingTo outputFileURL: URL,
                                from connections: [AVCaptureConnection],
                                error: Error?) {
        // The system reports an error even when the file saved fine; check the success flag.
        let finished = (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool
        let ok = error == nil || finished == true
        Task { @MainActor in
            self.isRecording = false
            self.recordingStart = nil
            if ok {
                self.lastFile = outputFileURL
                self.status = "Saved \(outputFileURL.lastPathComponent)"
            } else {
                self.status = "Recording failed: \(error?.localizedDescription ?? "unknown error")"
            }
        }
    }
}

/// Shows the live camera. Mirroring only affects what you see, never the saved file.
struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    let mirrored: Bool

    func makeNSView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ view: PreviewView, context: Context) {
        if let connection = view.previewLayer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirrored
        }
    }

    final class PreviewView: NSView {
        let previewLayer = AVCaptureVideoPreviewLayer()
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer = previewLayer
        }
        required init?(coder: NSCoder) { fatalError() }
    }
}
