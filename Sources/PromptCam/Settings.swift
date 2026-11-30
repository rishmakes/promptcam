import SwiftUI

/// Everything the user can change. Each value is saved to UserDefaults as it changes.
@Observable
final class Settings {
    var script: String { didSet { save(script, "script") } }
    var fontSize: Double { didSet { save(fontSize, "fontSize") } }
    /// Scroll speed in points per second.
    var speed: Double { didSet { save(speed, "speed") } }
    /// Fraction of the preview width the text uses.
    var textWidth: Double { didSet { save(textWidth, "textWidth") } }
    /// Fraction of the preview height the prompter panel uses.
    var panelHeight: Double { didSet { save(panelHeight, "panelHeight") } }
    var panelOpacity: Double { didSet { save(panelOpacity, "panelOpacity") } }
    var mirrorText: Bool { didSet { save(mirrorText, "mirrorText") } }
    var mirrorPreview: Bool { didSet { save(mirrorPreview, "mirrorPreview") } }
    var showGuide: Bool { didSet { save(showGuide, "showGuide") } }
    var countdown: Int { didSet { save(countdown, "countdown") } }
    var quality: String { didSet { save(quality, "quality") } }
    var cameraID: String { didSet { save(cameraID, "cameraID") } }
    var micID: String { didSet { save(micID, "micID") } }
    var outputPath: String { didSet { save(outputPath, "outputPath") } }
    /// The picked background (photo or video). Empty means none (your real room).
    var backgroundPath: String { didSet { save(backgroundPath, "backgroundVideoPath") } }
    /// Everything on the background shelf.
    var backgrounds: [String] { didSet { save(backgrounds, "backgrounds") } }

    /// Portrait blur on whatever is behind you (0 to 1).
    var backgroundBlur: Double { didSet { save(backgroundBlur, "backgroundBlur") } }

    /// Mirror only me, in the saved footage too. The background is not flipped.
    var flipMe: Bool { didSet { save(flipMe, "flipMe") } }

    /// True when a background is picked and its file is still there.
    var hasBackground: Bool {
        !backgroundPath.isEmpty && FileManager.default.fileExists(atPath: backgroundPath)
    }

    /// Our own picture pipeline is needed for a background behind me, or blur.
    var needsPipeline: Bool { hasBackground || backgroundBlur > 0 }

    init() {
        flipMe = UserDefaults.standard.bool(forKey: "flipMe")
        backgroundBlur = UserDefaults.standard.object(forKey: "backgroundBlur") as? Double ?? 0
        let picked = UserDefaults.standard.string(forKey: "backgroundVideoPath") ?? ""
        backgroundPath = picked
        // A background picked before the shelf existed goes on the shelf.
        backgrounds = UserDefaults.standard.stringArray(forKey: "backgrounds") ?? (picked.isEmpty ? [] : [picked])
        let d = UserDefaults.standard
        script = d.string(forKey: "script") ?? "Paste your script here.\n\nOne idea per line reads best."
        fontSize = d.object(forKey: "fontSize") as? Double ?? 44
        speed = d.object(forKey: "speed") as? Double ?? 60
        textWidth = d.object(forKey: "textWidth") as? Double ?? 0.8
        panelHeight = d.object(forKey: "panelHeight") as? Double ?? 0.4
        panelOpacity = d.object(forKey: "panelOpacity") as? Double ?? 0.55
        mirrorText = d.bool(forKey: "mirrorText")
        mirrorPreview = d.object(forKey: "mirrorPreview") as? Bool ?? true
        showGuide = d.object(forKey: "showGuide") as? Bool ?? true
        countdown = d.object(forKey: "countdown") as? Int ?? 3
        quality = d.string(forKey: "quality") ?? "1080p"
        cameraID = d.string(forKey: "cameraID") ?? ""
        micID = d.string(forKey: "micID") ?? ""
        outputPath = d.string(forKey: "outputPath")
            ?? URL.moviesDirectory.appending(path: "Prompt Cam", directoryHint: .isDirectory).path
    }

    private func save(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }
}
