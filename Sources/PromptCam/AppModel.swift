import SwiftUI

/// Scrolls the script at a steady speed while running.
@Observable
final class Prompter {
    var offset: Double = 0
    var running = false
    var dragBase: Double?

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastTick = Date()
    @ObservationIgnored private let settings: Settings

    /// Where each paragraph starts (filled in by the prompter view).
    @ObservationIgnored var lineTops: [CGFloat] = []
    /// True while the mouse is over the prompter, so the scroll wheel moves the script.
    @ObservationIgnored var hovering = false
    /// True while recording: no jumping or scrolling by hand.
    @ObservationIgnored var locked = false
    @ObservationIgnored private var scrollMonitor: Any?

    init(settings: Settings) {
        self.settings = settings
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, self.hovering, !self.locked else { return event }
            let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 12
            self.offset = max(0, self.offset - dy)
            return nil
        }
    }

    /// Bring the next paragraph to the reading band.
    func nextLine() {
        if let t = lineTops.first(where: { $0 > offset + 2 }) { offset = t }
    }

    /// Bring the previous paragraph to the reading band.
    func previousLine() {
        offset = lineTops.last(where: { $0 < offset - 2 }) ?? 0
    }

    func play() {
        guard !running else { return }
        running = true
        lastTick = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func pause() {
        running = false
        timer?.invalidate()
        timer = nil
    }

    func reset() {
        pause()
        offset = 0
    }

    private func tick() {
        let now = Date()
        offset += settings.speed * now.timeIntervalSince(lastTick)
        lastTick = now
    }
}

/// Ties settings, camera and prompter together so one button does everything.
@Observable
final class AppModel {
    let settings = Settings()
    let camera = CameraModel()
    let prompter: Prompter
    var countdownLeft = 0
    var showSettings = true
    /// Seconds until the empty-room photo; 0 when not taking one.
    var snapLeft = 0

    @ObservationIgnored private var snapTask: Task<Void, Never>?

    @ObservationIgnored private var countdownTask: Task<Void, Never>?

    init() { prompter = Prompter(settings: settings) }

    var outputFolder: URL { URL(fileURLWithPath: settings.outputPath) }

    /// Record button: start (after the countdown), or stop.
    func toggleRecord() {
        if snapLeft > 0 { return }
        if camera.isRecording {
            camera.stopRecording()
            prompter.pause()
            return
        }
        if countdownLeft > 0 {
            countdownTask?.cancel()
            countdownLeft = 0
            return
        }
        countdownTask = Task {
            var left = settings.countdown
            while left > 0 {
                countdownLeft = left
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { countdownLeft = 0; return }
                left -= 1
            }
            countdownLeft = 0
            // Start from wherever the script is now. "Back to top" resets it.
            prompter.pause()
            camera.startRecording(to: outputFolder)
            prompter.play()
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = outputFolder
        panel.prompt = "Save takes here"
        if panel.runModal() == .OK, let url = panel.url {
            settings.outputPath = url.path
        }
    }

    // MARK: backgrounds

    static let shelfSize = 9
    var shelfFull: Bool { settings.backgrounds.count >= Self.shelfSize }
    /// Camera is busy recording or about to, so the background must not change.
    var backgroundLocked: Bool { camera.isRecording || countdownLeft > 0 || snapLeft > 0 }

    /// The shelf keeps its own copies here, so moving or deleting the original changes nothing.
    private var shelfFolder: URL {
        let url = URL.applicationSupportDirectory.appending(path: "PromptCam/Backgrounds", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Empty path means no background.
    func selectBackground(_ path: String) {
        settings.backgroundPath = path
        camera.backgroundChanged(settings: settings)
    }

    func addBackgrounds() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .movie, .mpeg4Movie, .quickTimeMovie]
        panel.prompt = "Add to shelf"
        guard panel.runModal() == .OK else { return }
        var added: [String] = []
        for url in panel.urls.prefix(Self.shelfSize - settings.backgrounds.count) {
            let copy = shelfFolder.appending(path: "\(UUID().uuidString.prefix(8))-\(url.lastPathComponent)")
            do {
                try FileManager.default.copyItem(at: url, to: copy)
                added.append(copy.path)
            } catch {
                camera.status = "Could not add \(url.lastPathComponent)."
            }
        }
        settings.backgrounds += added
        if let first = added.first { selectBackground(first) }
    }

    func removeBackground(_ path: String) {
        settings.backgrounds.removeAll { $0 == path }
        if settings.backgroundPath == path { selectBackground("") }
        // Only delete our own copy, never the user's original file.
        if path.hasPrefix(shelfFolder.path) { try? FileManager.default.removeItem(atPath: path) }
    }

    /// Counts down so you can step out, photographs the room, and picks it as the background.
    /// Pressing the button again cancels.
    func snapRoom() {
        if snapLeft > 0 {
            snapTask?.cancel()
            return
        }
        guard !backgroundLocked, !shelfFull, camera.cameraAllowed else { return }
        snapLeft = 10
        camera.snapping = true
        camera.backgroundChanged(settings: settings)
        snapTask = Task {
            defer {
                snapLeft = 0
                camera.snapping = false
                camera.backgroundChanged(settings: settings)
            }
            while snapLeft > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                if snapLeft == 1 { break }
                snapLeft -= 1
            }
            let stamp = Date().formatted(.verbatim(
                "\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
                timeZone: .current, calendar: .current))
            let url = shelfFolder.appending(path: "room-\(stamp).png")
            camera.takePhoto(to: url) { ok in
                Task { @MainActor in
                    guard ok else { self.camera.status = "Could not take the room photo."; return }
                    self.settings.backgrounds.append(url.path)
                    self.selectBackground(url.path)
                    self.camera.status = "Room photo saved."
                }
            }
            // Keep the pipeline on until the photo has been taken.
            try? await Task.sleep(for: .seconds(1))
        }
    }

    func revealLast() {
        if let url = camera.lastFile {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(outputFolder)
        }
    }
}
