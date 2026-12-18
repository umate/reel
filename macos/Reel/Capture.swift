import AVFoundation
import AppKit
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

enum CaptureMode: CaseIterable {
    case area, window

    var title: String {
        switch self {
        case .area: "Area"
        case .window: "Window"
        }
    }

    var icon: String {
        switch self {
        case .area: "viewfinder"
        case .window: "macwindow"
        }
    }
}

/// A window the user can pick, in overlay coordinates (top-left origin, points).
struct PickableWindow: Equatable {
    let id: CGWindowID
    let frame: CGRect
}

/// Everything the overlay, toolbar and HUD show (Screen-1, Screen-2).
@MainActor @Observable final class CaptureSession {
    enum Phase { case selecting, recording }

    let bounds: CGRect // the screen, in overlay coordinates
    var mode: CaptureMode
    var photo = false // a screenshot instead of a recording
    var phase = Phase.selecting
    var area = CGRect.zero // drawn by the user; nothing until they drag
    var windows: [PickableWindow] = [] // front to back
    var hoveredWindow: PickableWindow?
    var pickedWindow: PickableWindow?
    var mic = false // off at the start of every recording
    /// The mic picked in the toolbar's list; nil follows the macOS default input.
    var micID = UserDefaults.standard.string(forKey: "micID") {
        didSet { UserDefaults.standard.set(micID, forKey: "micID") }
    }
    var showClicks = UserDefaults.standard.object(forKey: "showClicks") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showClicks, forKey: "showClicks") }
    }
    var elapsed: Double = 0
    var isPaused = false
    var micMuted = false
    var micLevel: Float = -160 // dBFS, for the HUD's meter

    init(mode: CaptureMode, bounds: CGRect) {
        self.mode = mode
        self.bounds = bounds
    }

    var selection: CGRect? {
        switch mode {
        case .window: pickedWindow?.frame
        case .area: area.width >= 16 && area.height >= 16 ? area : nil
        }
    }
}

/// Runs the select → record → stop flow and owns the overlay panels.
@MainActor final class Capture {
    static let shared = Capture()
    /// Elapsed seconds while recording, nil when idle. The menu bar draws its pill from this.
    var onRecordingTick: ((Double?) -> Void)?

    private var session: CaptureSession?
    private var screen: NSScreen?
    private var overlay: KeyPanel?
    private var hud: KeyPanel?
    private var recorder: Recorder?
    private var isStarting = false
    private var timer: Timer?
    private var keyMonitor: Any?
    private var clickLayer: ClickLayer?
    private var startedAt = Date()
    private var pausedTotal: TimeInterval = 0
    private var pausedAt: Date?

    var isRecording: Bool { recorder != nil }
    var isSelecting: Bool { session?.phase == .selecting }

    func begin(_ mode: CaptureMode, photo: Bool = false) {
        guard !isRecording else { return }
        if let session { // overlay already open: switch
            session.mode = mode
            session.photo = photo
            return
        }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            return Toast.failed("Reel needs Screen Recording access",
                                "System Settings › Privacy & Security › Screen & System Audio Recording → turn on Reel, then try again.")
        }
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        let session = CaptureSession(mode: mode, bounds: CGRect(origin: .zero, size: screen.frame.size))
        session.windows = pickableWindows(on: screen)
        session.photo = photo
        self.session = session
        self.screen = screen

        let panel = KeyPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: SelectionOverlay(session: session,
            record: { [weak self] in Task { await self?.record() } },
            cancel: { [weak self] in self?.close() }))
        panel.setFrame(screen.frame, display: true)
        overlay = panel
        activateReel()
        panel.makeKeyAndOrderFront(nil)
        // Return / keypad Enter records, Esc cancels. An AppKit monitor, so it works whatever SwiftUI has focused.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, isSelecting else { return event }
            switch event.keyCode {
            case 36, 76: Task { await self.record() }
            case 53: close()
            default: return event
            }
            return nil
        }
    }

    private func record() async {
        guard let session, let screen, let selection = session.selection, !isRecording, !isStarting else { return }
        isStarting = true // ↩ and the Record button can both fire while we await below
        defer { isStarting = false }
        do {
            if !session.photo, session.mic, !(await AVCaptureDevice.requestAccess(for: .audio)) {
                Toast.failed("Recording without microphone", "Allow Reel in System Settings › Privacy & Security › Microphone.")
                session.mic = false
            }
            if !session.photo, session.showClicks { clickLayer = ClickLayer(screen: screen) }
            let content = try await shareableContent(listing: clickLayer?.windowID)
            guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else {
                throw ReelError(errorDescription: "Couldn't find this display")
            }
            let rings = content.windows.filter { $0.windowID == clickLayer?.windowID }
            let filter: SCContentFilter
            var sourceRect: CGRect? = selection
            if session.mode == .window, let picked = session.pickedWindow,
               let window = content.windows.first(where: { $0.windowID == picked.id }) {
                if session.photo { // just the window, with its rounded corners
                    filter = SCContentFilter(desktopIndependentWindow: window)
                    sourceRect = nil
                } else { // the window cropped from the screen, so the click rings show on top
                    filter = SCContentFilter(display: display, including: [window] + rings)
                }
            } else {
                // Leave Reel's own overlay and HUD out of the capture, but keep the click rings.
                let reel = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
                filter = SCContentFilter(display: display, excludingApplications: reel, exceptingWindows: rings)
            }
            let points = sourceRect?.size ?? filter.contentRect.size
            let pixels = CGSize(width: points.width * CGFloat(filter.pointPixelScale), height: points.height * CGFloat(filter.pointPixelScale))
            if session.photo { return try await screenshot(filter, sourceRect, pixels) }
            let recorder = try Recorder(filter: filter, sourceRect: sourceRect, pixelSize: pixels, mic: session.mic, micID: session.micID,
                                        url: try outputURL("Reel Recording", "mov"))
            try await recorder.start()
            guard self.session === session else { // cancelled (esc) while starting: discard what we began
                if let url = try? await recorder.stop() { try? FileManager.default.removeItem(at: url) }
                return
            }
            self.recorder = recorder
        } catch {
            close()
            return Toast.failed(session.photo ? "Couldn't take screenshot" : "Couldn't start recording", error.localizedDescription)
        }

        session.phase = .recording
        overlay?.ignoresMouseEvents = true // the dim and frame stay, clicks go through
        showHUD(session, screen)
        startedAt = Date()
        pausedTotal = 0
        pausedAt = nil
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in // fast enough for the level meter
            MainActor.assumeIsolated { Capture.shared.tick() }
        }
        tick()
    }

    /// Saves a PNG to ~/Documents/Reel, copies it and shows the toast.
    private func screenshot(_ filter: SCContentFilter, _ sourceRect: CGRect?, _ pixels: CGSize) async throws {
        let config = SCStreamConfiguration()
        if let sourceRect { config.sourceRect = sourceRect }
        config.width = Int(pixels.width)
        config.height = Int(pixels.height)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        close()
        let url = try outputURL("Reel Screenshot", "png")
        guard let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ReelError(errorDescription: "Couldn't create \(url.lastPathComponent)")
        }
        CGImageDestinationAddImage(file, image, nil)
        guard CGImageDestinationFinalize(file) else { throw ReelError(errorDescription: "Couldn't write \(url.lastPathComponent)") }
        copyToPasteboard(url)
        Recents.shared.add(url)
        Toast.done("Copied", url)
    }

    private func tick() {
        let paused = pausedTotal + (pausedAt.map { Date().timeIntervalSince($0) } ?? 0)
        session?.elapsed = Date().timeIntervalSince(startedAt) - paused
        session?.micLevel = recorder?.micLevel ?? -160
        onRecordingTick?(session?.elapsed)
    }

    func togglePause() {
        guard let recorder, let session else { return }
        session.isPaused.toggle()
        recorder.setPaused(session.isPaused)
        if session.isPaused { pausedAt = Date() } else if let pausedAt { pausedTotal += Date().timeIntervalSince(pausedAt); self.pausedAt = nil }
    }

    func toggleMic() {
        guard let recorder, let session, session.mic else { return }
        session.micMuted.toggle()
        recorder.setMicMuted(session.micMuted)
    }

    /// Stops recording and opens the result in the editor. Does nothing when not recording.
    func stop() async {
        guard let recorder else { return }
        self.recorder = nil
        close()
        do {
            Editor.open(try await recorder.stop(), isRecording: true)
        } catch {
            Toast.failed("Recording failed", error.localizedDescription)
        }
    }

    private func close() {
        timer?.invalidate()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        clickLayer?.close()
        clickLayer = nil
        overlay?.close()
        hud?.close()
        overlay = nil
        hud = nil
        session = nil
        onRecordingTick?(nil)
    }

    private func showHUD(_ session: CaptureSession, _ screen: NSScreen) {
        let view = NSHostingView(rootView: RecordingHUD(session: session))
        let size = view.fittingSize
        let local = belowSelection(session.selection ?? session.bounds, size: size, in: session.bounds)
        // Overlay coordinates are top-left; AppKit's are bottom-left.
        let origin = NSPoint(x: screen.frame.minX + local.x, y: screen.frame.maxY - local.y - size.height)
        let panel = KeyPanel(contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = view
        panel.orderFrontRegardless()
        hud = panel
    }
}

/// What ScreenCaptureKit can capture, once it lists `window`: a window opened a moment ago can take a beat to appear.
func shareableContent(listing window: CGWindowID?) async throws -> SCShareableContent {
    for _ in 0..<20 {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        if window == nil || content.windows.contains(where: { $0.windowID == window }) { return content }
        try await Task.sleep(for: .milliseconds(50))
    }
    throw ReelError(errorDescription: "Couldn't set up Show clicks")
}

/// Where a toolbar or HUD of `size` goes: centred 20pt below the selection, or inside its
/// bottom edge when there's no room below (e.g. full screen).
func belowSelection(_ selection: CGRect, size: CGSize, in bounds: CGRect) -> CGPoint {
    var y = selection.maxY + 20
    if y + size.height > bounds.maxY - 20 { y = min(selection.maxY, bounds.maxY) - size.height - 40 }
    let x = min(max(selection.midX - size.width / 2, bounds.minX + 12), bounds.maxX - size.width - 12)
    return CGPoint(x: x, y: max(y, bounds.minY + 12))
}

/// Resizes `rect` by dragging the handle at (dx, dy), each -1 (left/top), 0 or 1 (right/bottom).
func resized(_ rect: CGRect, handle: (dx: Int, dy: Int), by t: CGSize) -> CGRect {
    var minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
    if handle.dx == -1 { minX += t.width } else if handle.dx == 1 { maxX += t.width }
    if handle.dy == -1 { minY += t.height } else if handle.dy == 1 { maxY += t.height }
    return CGRect(x: min(minX, maxX), y: min(minY, maxY), width: abs(maxX - minX), height: abs(maxY - minY))
}

/// Normal app windows on `screen`, front to back, in overlay coordinates.
/// CGWindowList gives bounds and order without Screen Recording access.
private func pickableWindows(on screen: NSScreen) -> [PickableWindow] {
    let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
    let origin = CGPoint(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY) // screen's top-left in CG coordinates
    let local = CGRect(origin: .zero, size: screen.frame.size)
    let me = ProcessInfo.processInfo.processIdentifier
    return info.compactMap { w in
        guard w[kCGWindowLayer as String] as? Int == 0,
              w[kCGWindowOwnerPID as String] as? pid_t != me,
              let id = w[kCGWindowNumber as String] as? CGWindowID,
              let dict = w[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: dict),
              bounds.width > 40, bounds.height > 40 else { return nil }
        let frame = bounds.offsetBy(dx: -origin.x, dy: -origin.y)
        return frame.intersects(local) ? PickableWindow(id: id, frame: frame) : nil
    }
}

/// e.g. ~/Documents/Reel/Reel Recording 2026-11-15 14.32.mov, sorting by date (a colon isn't allowed in Finder names).
private func outputURL(_ base: String, _ ext: String) throws -> URL {
    let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Reel")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH.mm" // 24-hour
    return freeURL(in: dir, base: "\(base) \(formatter.string(from: Date()))", ext: ext)
}

extension NSScreen {
    var displayID: CGDirectDisplayID { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0 }
}
