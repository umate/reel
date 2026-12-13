import AVFoundation
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// State behind the editor window (Screen-3). The clip is encoded only when the user saves or copies.
@MainActor @Observable final class EditorModel {
    let source: URL
    /// True for Reel's own recordings: once exported, the raw .mov goes to the Trash. Never for the user's videos.
    let trashSourceOnSave: Bool
    let player: AVPlayer
    private(set) var duration: Double = 0
    private(set) var videoSize: CGSize = .zero
    private(set) var thumbnails: [NSImage] = []
    private(set) var currentTime: Double = 0
    private(set) var isPlaying = false

    var trim: ClosedRange<Double> = 0...0 { didSet { clearResult() } }
    var options = ExportOptions(format: .mp4, maxWidth: 1080, fps: 30) {
        didSet {
            clearResult()
            // The preview plays at the export speed.
            player.defaultRate = Float(options.speed)
            if isPlaying { player.rate = Float(options.speed) }
        }
    }

    /// The running export, or the last one's result until the settings change.
    private(set) var conversion: Conversion?
    /// Closes the editor window; set by `Editor.open`.
    @ObservationIgnored var close: () -> Void = {}

    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private let workDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("Reel").appendingPathComponent(UUID().uuidString)

    init(source: URL, trashSourceOnSave: Bool = false) {
        self.source = source
        self.trashSourceOnSave = trashSourceOnSave
        player = AVPlayer(url: source)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.05, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
    }

    func load() async {
        let asset = AVURLAsset(url: source)
        duration = (try? await asset.load(.duration).seconds) ?? 0
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let (natural, transform) = try? await track.load(.naturalSize, .preferredTransform) {
            let size = natural.applying(transform)
            videoSize = CGSize(width: abs(size.width), height: abs(size.height))
        }
        trim = 0...duration
        thumbnails = await filmstrip(asset, count: 10)
    }

    // MARK: Playback, looping inside the trim range

    private func tick(_ time: Double) {
        currentTime = time
        if isPlaying && time >= trim.upperBound { seek(trim.lowerBound) }
    }

    func togglePlay() {
        if isPlaying {
            player.pause()
        } else {
            if currentTime < trim.lowerBound || currentTime >= trim.upperBound - 0.05 { seek(trim.lowerBound) }
            player.play()
        }
        isPlaying.toggle()
    }

    func seek(_ time: Double) {
        let t = min(max(time, 0), duration)
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = t
    }

    func stop() {
        player.pause()
        conversion?.cancel()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
    }

    // MARK: Export

    /// The options as ffmpeg sees them: no trim args when the whole clip is selected.
    var effectiveOptions: ExportOptions {
        var o = options
        o.trim = trim == 0...duration ? nil : trim
        return o
    }

    /// Encodes the trimmed clip to a temp file, then `finish` delivers it. Progress shows in the Export panel;
    /// closing the window cancels. Temp files are left for the OS to clean up, so a copied file stays valid.
    func export(then finish: @escaping @MainActor (URL) throws -> Conversion.Done) {
        guard conversion?.isRunning != true else { return }
        let job = Conversion(source: source, options: effectiveOptions)
        conversion = job
        let out = workDir.appendingPathComponent(UUID().uuidString)
            .appendingPathComponent(source.deletingPathExtension().lastPathComponent).appendingPathExtension(options.format.rawValue)
        Task {
            await job.run(to: out, then: finish)
            if case .cancelled = job.state, conversion === job { conversion = nil }
        }
    }

    func cancelExport() { conversion?.cancel() }

    private func clearResult() { if conversion?.isRunning == false { conversion = nil } }

    func copy() {
        export { out in
            copyToPasteboard(out)
            Toast.done("Copied", out)
            self.close()
            return .init(title: "Copied", file: out, canReveal: false)
        }
    }

    func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = source.deletingPathExtension().appendingPathExtension(options.format.rawValue).lastPathComponent
        panel.directoryURL = source.deletingLastPathComponent()
        panel.allowedContentTypes = [UTType(filenameExtension: options.format.rawValue)].compactMap { $0 }
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        export { out in
            // Copy next to the destination first, so a failed copy never costs the file being replaced
            // (the save panel already asked before replacing it).
            let fm = FileManager.default
            let staged = dest.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString)-\(dest.lastPathComponent)")
            defer { try? fm.removeItem(at: staged) }
            try fm.copyItem(at: out, to: staged)
            if fm.fileExists(atPath: dest.path) { _ = try fm.replaceItemAt(dest, withItemAt: staged) } else { try fm.moveItem(at: staged, to: dest) }
            Recents.shared.add(dest)
            if self.trashSourceOnSave { try? self.trashSource() } // the export is safely written; Trash is recoverable
            // Saving is the end of the job: close the editor so it doesn't come back with Reel, and confirm in a toast.
            Toast.done("Saved", dest)
            self.close()
            return .init(title: "Saved", file: dest, canReveal: true)
        }
    }

    /// Moves the recording to the Trash (recoverable), never deletes outright.
    func trashSource() throws {
        try FileManager.default.trashItem(at: source, resultingItemURL: nil)
    }
}

private func filmstrip(_ asset: AVURLAsset, count: Int) async -> [NSImage] {
    guard let duration = try? await asset.load(.duration).seconds, duration > 0 else { return [] }
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 240, height: 240)
    var images: [NSImage] = []
    for i in 0..<count {
        let time = CMTime(seconds: duration * (Double(i) + 0.5) / Double(count), preferredTimescale: 600)
        if let (image, _) = try? await generator.image(at: time) {
            images.append(NSImage(cgImage: image, size: .zero))
        }
    }
    return images
}

/// Opens one editor window per file.
@MainActor enum Editor {
    private static var windows: [URL: (window: NSWindow, closer: Closer)] = [:]

    /// Cleans up when the window closes; dropping it from `windows` releases the model and player.
    private final class Closer: NSObject, NSWindowDelegate {
        let onClose: () -> Void
        init(_ onClose: @escaping () -> Void) { self.onClose = onClose }
        func windowWillClose(_ notification: Notification) { onClose() }
    }

    static func open(_ file: URL, isRecording: Bool = false) {
        if let window = windows[file]?.window {
            activateReel()
            return window.makeKeyAndOrderFront(nil)
        }
        let model = EditorModel(source: file, trashSourceOnSave: isRecording)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 716),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = file.lastPathComponent
        window.minSize = NSSize(width: 860, height: 620)
        window.isReleasedWhenClosed = false
        model.close = { [weak window] in window?.close() }
        window.contentView = NSHostingView(rootView: EditorView(model: model, close: model.close))
        window.center()
        let closer = Closer {
            model.stop()
            windows[file] = nil
        }
        window.delegate = closer
        windows[file] = (window, closer)
        activateReel()
        window.makeKeyAndOrderFront(nil)
        Task { await model.load() }
    }
}
