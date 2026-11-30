import AVFoundation
import SwiftUI

@main
struct PromptCamApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        WindowGroup {
            ContentView()
                .frame(minWidth: 900, minHeight: 560)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1280, height: 760)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct ContentView: View {
    @State private var app = AppModel()

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                PreviewArea(app: app)
                ControlBar(app: app)
            }
            if app.showSettings {
                Divider()
                SettingsPanel(app: app).frame(width: 330)
            }
        }
        .background(Color.black)
        .task { await app.camera.start(settings: app.settings) }
    }
}

/// Camera picture with the prompter laid over the top, near the lens.
struct PreviewArea: View {
    var app: AppModel

    var body: some View {
        let s = app.settings
        GeometryReader { g in
            ZStack(alignment: .top) {
                Color.black
                if app.camera.backgroundActive {
                    ComposedPreview(model: app.camera, mirrored: s.mirrorPreview)
                } else {
                    CameraPreview(session: app.camera.session, mirrored: s.mirrorPreview)
                }
                if s.showGuide {
                    Rectangle()
                        .strokeBorder(.white.opacity(0.6), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                        .frame(width: g.size.height * 9 / 16, height: g.size.height)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                }
                PrompterView(app: app)
                    .frame(height: g.size.height * s.panelHeight)
                if app.countdownLeft > 0 {
                    Text("\(app.countdownLeft)")
                        .font(.system(size: 160, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .shadow(radius: 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if app.snapLeft > 0 {
                    VStack(spacing: 0) {
                        Text("Step out of the picture").font(.system(size: 34, weight: .bold))
                        Text("\(app.snapLeft)").font(.system(size: 140, weight: .bold, design: .rounded))
                    }
                    .foregroundStyle(.white)
                    .shadow(radius: 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                }
                if !app.camera.cameraAllowed {
                    Text(app.camera.status)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct StepButton: View {
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(.black.opacity(0.55), in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.35)))
        }
        .buttonStyle(.plain)
        .help(symbol == "chevron.up" ? "Previous paragraph" : "Next paragraph")
    }
}

private struct LineTopKey: PreferenceKey {
    static let defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}

struct PrompterView: View {
    var app: AppModel
    /// Where each line starts, so a click can bring that line to the reading band.
    @State private var lineTops: [Int: CGFloat] = [:]

    var body: some View {
        let s = app.settings
        let lines = s.script.components(separatedBy: "\n")
        GeometryReader { g in
            let readLine = g.size.height * 0.3
            ZStack(alignment: .top) {
                Color.black.opacity(s.panelOpacity)
                Rectangle()
                    .fill(.yellow.opacity(0.14))
                    .frame(height: s.fontSize * 1.3)
                    .offset(y: readLine - s.fontSize * 0.1)
                VStack(spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                        Text(line.isEmpty ? " " : line)
                            .font(.system(size: s.fontSize, weight: .semibold))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .fixedSize(horizontal: false, vertical: true)
                            .background(GeometryReader { lg in
                                Color.clear.preference(key: LineTopKey.self,
                                                       value: [i: lg.frame(in: .named("script")).minY])
                            })
                            .contentShape(Rectangle())
                            // Click a line to start from there (not while recording).
                            .onTapGesture {
                                guard !app.camera.isRecording, let top = lineTops[i] else { return }
                                app.prompter.offset = top
                            }
                    }
                }
                .coordinateSpace(name: "script")
                .onPreferenceChange(LineTopKey.self) { tops in
                    lineTops = tops
                    app.prompter.lineTops = tops.sorted { $0.key < $1.key }.map(\.value)
                }
                    .frame(width: g.size.width * s.textWidth)
                    .fixedSize(horizontal: false, vertical: true)
                    .scaleEffect(x: s.mirrorText ? -1 : 1, y: 1)
                    .offset(y: readLine - app.prompter.offset)

                // Up / down: jump one paragraph. Hidden while recording.
                if !app.camera.isRecording {
                    VStack(spacing: 8) {
                        StepButton(symbol: "chevron.up") { app.prompter.previousLine() }
                        StepButton(symbol: "chevron.down") { app.prompter.nextLine() }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 20)
                    .offset(y: max(8, readLine - 30))
                }
            }
            .onContinuousHover { phase in
                if case .active = phase { app.prompter.hovering = true } else { app.prompter.hovering = false }
            }
            .onChange(of: app.camera.isRecording, initial: true) { app.prompter.locked = app.camera.isRecording }
            .frame(width: g.size.width, height: g.size.height, alignment: .top)
            .clipped()
            .mask(
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.1),
                    .init(color: .black, location: 0.9),
                    .init(color: .clear, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture()
                    .onChanged { v in
                        if app.prompter.dragBase == nil { app.prompter.dragBase = app.prompter.offset }
                        app.prompter.offset = max(0, (app.prompter.dragBase ?? 0) - v.translation.height)
                    }
                    .onEnded { _ in app.prompter.dragBase = nil }
            )
        }
    }
}

struct ControlBar: View {
    var app: AppModel

    var body: some View {
        HStack(spacing: 14) {
            Button {
                app.toggleRecord()
            } label: {
                HStack {
                    Image(systemName: app.camera.isRecording ? "stop.circle.fill" : "record.circle.fill")
                        .font(.title2)
                    Text(app.camera.isRecording ? "Stop" : (app.countdownLeft > 0 ? "Cancel" : "Record"))
                }
                .foregroundStyle(.red)
            }
            .keyboardShortcut(.space, modifiers: [])
            .help("Space")

            if let start = app.camera.recordingStart {
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    let t = Int(Date().timeIntervalSince(start))
                    Text(String(format: "%d:%02d", t / 60, t % 60))
                        .monospacedDigit()
                        .foregroundStyle(.red)
                }
            }

            Button(app.prompter.running ? "Pause scroll" : "Play scroll") {
                app.prompter.running ? app.prompter.pause() : app.prompter.play()
            }
            Button("Back to top") { app.prompter.reset() }

            Text(app.camera.status)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Button("Show file") { app.revealLast() }
            Button(app.showSettings ? "Hide settings" : "Settings") { app.showSettings.toggle() }
        }
        .padding(12)
        .background(Color(white: 0.1))
    }
}

struct SettingsPanel: View {
    @Bindable var app: AppModel

    var body: some View {
        @Bindable var s = app.settings
        Form {
            Section("Script") {
                TextEditor(text: $s.script)
                    .font(.system(size: 14))
                    .frame(minHeight: 180)
            }
            Section("Teleprompter") {
                LabeledSlider(title: "Text size", value: $s.fontSize, range: 20...90, format: "%.0f")
                LabeledSlider(title: "Speed", value: $s.speed, range: 10...200, format: "%.0f")
                LabeledSlider(title: "Text width", value: $s.textWidth, range: 0.4...1, format: "%.2f")
                LabeledSlider(title: "Panel height", value: $s.panelHeight, range: 0.2...0.8, format: "%.2f")
                LabeledSlider(title: "Panel darkness", value: $s.panelOpacity, range: 0...0.9, format: "%.2f")
                Toggle("Flip text (for mirror glass)", isOn: $s.mirrorText)
                Stepper("Countdown: \(s.countdown) s", value: $s.countdown, in: 0...10)
            }
            Section("Camera") {
                Picker("Camera", selection: $s.cameraID) {
                    Text("Default").tag("")
                    ForEach(app.camera.cameras, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                }
                Picker("Microphone", selection: $s.micID) {
                    Text("Default").tag("")
                    ForEach(app.camera.mics, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                }
                Picker("Quality", selection: $s.quality) {
                    Text("720p").tag("720p")
                    Text("1080p").tag("1080p")
                    Text("4K").tag("4K")
                }
                Toggle("Mirror my preview", isOn: $s.mirrorPreview)
                Toggle("Show 9:16 guide", isOn: $s.showGuide)
            }
            Section("Background") {
                BackgroundShelf(app: app)
                Button(app.snapLeft > 0 ? "Cancel photo" : "Snap my empty room (10 s)") { app.snapRoom() }
                    .disabled(app.snapLeft == 0 && (app.backgroundLocked || app.shelfFull))
                LabeledSlider(title: "Blur background", value: $s.backgroundBlur, range: 0...1, format: "%.2f")
                Toggle("Flip only me (background stays)", isOn: $s.flipMe)
                    .disabled(!s.hasBackground)
                if !s.hasBackground {
                    Text("To flip only you, pick a background first. Your empty room works.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("Right-click a background to remove it. Turn off the macOS camera Background effect when using these.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Section("Save to") {
                Text(s.outputPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Button("Choose folder") { app.chooseFolder() }
            }
        }
        .formStyle(.grouped)
        .onChange(of: s.cameraID) { app.camera.configure(settings: app.settings) }
        .onChange(of: s.micID) { app.camera.configure(settings: app.settings) }
        .onChange(of: s.quality) { app.camera.configure(settings: app.settings) }
        .onChange(of: s.backgroundBlur) { app.camera.blurChanged(settings: app.settings) }
        .onChange(of: s.flipMe) { app.camera.blurChanged(settings: app.settings) }
    }
}

struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: format, value)).foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: $value, in: range)
        }
    }
}

/// Thumbnails of your backgrounds: click one to use it.
struct BackgroundShelf: View {
    var app: AppModel

    var body: some View {
        let s = app.settings
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            tile(selected: !s.hasBackground, help: "Your real room") {
                app.selectBackground("")
            } content: {
                Text("None").font(.callout)
            }
            ForEach(s.backgrounds, id: \.self) { path in
                let url = URL(fileURLWithPath: path)
                tile(selected: s.backgroundPath == path, help: url.lastPathComponent) {
                    app.selectBackground(path)
                } content: {
                    Thumbnail(url: url)
                }
                .contextMenu { Button("Remove") { app.removeBackground(path) }.disabled(app.backgroundLocked) }
            }
            if !app.shelfFull {
                tile(selected: false, help: "Add photos or videos") {
                    app.addBackgrounds()
                } content: {
                    Image(systemName: "plus").font(.title2)
                }
            }
        }
        .disabled(app.backgroundLocked)
    }

    private func tile(selected: Bool, help: String, action: @escaping () -> Void,
                      @ViewBuilder content: () -> some View) -> some View {
        Button(action: action) {
            Color.white.opacity(0.08)
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .overlay { content() }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(selected ? Color.accentColor : .white.opacity(0.15), lineWidth: selected ? 3 : 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private struct Thumbnail: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .allowsHitTesting(false)
        .task(id: url) {
            if BackgroundCompositor.isImage(url) {
                image = NSImage(contentsOf: url)
            } else {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 320, height: 320)
                if let frame = try? await generator.image(at: .zero).image {
                    image = NSImage(cgImage: frame, size: .zero)
                }
            }
        }
    }
}
