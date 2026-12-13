import AppKit
import ScreenCaptureKit
import SwiftUI
import XCTest
@testable import Reel

final class ReelTests: XCTestCase {
    var dir: URL!
    var clip: URL! // 4 s, 1441×901 (odd size on purpose), with audio

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        clip = dir.appendingPathComponent("Screen Recording.mov")
        try run(ffmpegPath, ["-loglevel", "error", "-f", "lavfi", "-i", "testsrc=size=1441x901:rate=30",
                             "-f", "lavfi", "-i", "sine", "-t", "4", "-c:v", "libx264", "-pix_fmt", "yuv444p",
                             "-c:a", "aac", clip.path])
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: Quick Action hand-off

    func testRequestAcceptsKnownPresetAndVideo() {
        XCTAssertEqual(QuickActionRequest(reelURL(preset: "gif", path: clip.path))?.action, .convert(.quickGIF))
        XCTAssertEqual(QuickActionRequest(reelURL(preset: "mp4", path: clip.path))?.action, .convert(.quickMP4))
        XCTAssertEqual(QuickActionRequest(reelURL(preset: "trim", path: clip.path))?.action, .edit)
    }

    func testRequestRejectsUnknownPresetNonVideoAndOtherHosts() throws {
        let text = dir.appendingPathComponent("notes.txt")
        try "hi".write(to: text, atomically: true, encoding: .utf8)
        XCTAssertNil(QuickActionRequest(reelURL(preset: "slack", path: clip.path)))
        XCTAssertNil(QuickActionRequest(reelURL(preset: "gif", path: text.path)))
        XCTAssertNil(QuickActionRequest(reelURL(preset: "gif", path: "/does/not/exist.mov")))
        XCTAssertNil(QuickActionRequest(URL(string: "reel://delete?preset=gif&path=\(clip.path)")!))
    }

    // MARK: Output naming

    func testFreeURLNeverReusesAnExistingName() throws {
        let first = freeURL(next: clip, format: .gif)
        XCTAssertEqual(first.lastPathComponent, "Screen Recording.gif")
        try Data().write(to: first)
        XCTAssertEqual(freeURL(next: clip, format: .gif).lastPathComponent, "Screen Recording 2.gif")
    }

    // MARK: Encoding (real ffmpeg)

    func testQuickGIF() async throws {
        let out = dir.appendingPathComponent("out.gif")
        try await convert(clip, .quickGIF, to: out)
        let info = try probe(out)
        XCTAssertEqual(info.codec, "gif")
        XCTAssertEqual(info.width, 720)
        XCTAssertEqual(info.frames, 60, accuracy: 1) // 4 s × 15 fps; GIF stores delays in 1/100 s, so avg_frame_rate is unreliable
    }

    func testQuickMP4KeepsSmallerSourceAndEvensOddSize() async throws {
        let out = dir.appendingPathComponent("out.mp4")
        try await convert(clip, .quickMP4, to: out)
        let info = try probe(out)
        XCTAssertEqual(info.codec, "h264")
        XCTAssertEqual(info.width, 1440)  // 1441 is under the 1920 cap → kept, rounded to even
        XCTAssertEqual(info.height % 2, 0)
        XCTAssertTrue(info.hasAudio)
    }

    func testWebMWithTrim() async throws {
        let out = dir.appendingPathComponent("out.webm")
        try await convert(clip, ExportOptions(format: .webm, maxWidth: 480, trim: 1...3), to: out)
        let info = try probe(out)
        XCTAssertEqual(info.codec, "vp9")
        XCTAssertEqual(info.width, 480)
        XCTAssertEqual(info.duration, 2, accuracy: 0.15)
    }

    func testSpeedChangesLengthKeepsAudio() async throws {
        let fast = dir.appendingPathComponent("fast.mp4"), slow = dir.appendingPathComponent("slow.gif")
        try await convert(clip, ExportOptions(format: .mp4, maxWidth: 480, trim: 0...4, speed: 2), to: fast)
        try await convert(clip, ExportOptions(format: .gif, maxWidth: 240, fps: 10, speed: 0.5), to: slow)
        let f = try probe(fast), s = try probe(slow)
        XCTAssertEqual(f.duration, 2, accuracy: 0.15)
        XCTAssertTrue(f.hasAudio)
        XCTAssertEqual(s.frames, 80, accuracy: 3, "4 s at half speed is 8 s of 10 fps")
        XCTAssertEqual(formatSpeed(0.75), "0.75×")
        XCTAssertEqual(formatSpeed(2), "2×")
    }

    func testLowerQualityMakesSmallerGIF() async throws {
        let low = dir.appendingPathComponent("low.gif"), high = dir.appendingPathComponent("high.gif")
        try await convert(clip, ExportOptions(format: .gif, maxWidth: 480, fps: 10, quality: 0), to: low)
        try await convert(clip, ExportOptions(format: .gif, maxWidth: 480, fps: 10, quality: 1), to: high)
        XCTAssertLessThan(try size(low), try size(high))
    }

    func testNeverOverwritesExistingOutput() async throws {
        let out = dir.appendingPathComponent("taken.gif")
        try Data("keep me".utf8).write(to: out)
        do {
            try await convert(clip, .quickGIF, to: out)
            XCTFail("expected an error")
        } catch {}
        XCTAssertEqual(try String(contentsOf: out, encoding: .utf8), "keep me")
    }

    func testCancelStopsFFmpegAndRemovesPartialFile() async throws {
        let out = dir.appendingPathComponent("cancelled.webm")
        let task = Task { try await convert(clip, ExportOptions(format: .webm, quality: 1), to: out) }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        do {
            try await task.value
            XCTFail("expected cancellation")
        } catch is CancellationError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }

    // MARK: Bundled font

    func testInstrumentSerifIsRegistered() {
        XCTAssertNotNil(NSFont(name: "InstrumentSerif-Regular", size: 12))
        XCTAssertNotNil(NSFont(name: "InstrumentSerif-Italic", size: 12))
    }

    // MARK: Recents

    @MainActor func testRecentsNewestFirstNoDuplicatesSkipsDeletedAndPersists() throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let a = dir.appendingPathComponent("a.gif"), b = dir.appendingPathComponent("b.gif"), gone = dir.appendingPathComponent("gone.gif")
        for f in [a, b] { try Data().write(to: f) }
        let recents = Recents(defaults: defaults)
        recents.add(a); recents.add(gone); recents.add(b); recents.add(a)
        XCTAssertEqual(recents.files, [a, b, gone])
        XCTAssertEqual(recents.visible, [a, b])
        XCTAssertEqual(Recents(defaults: defaults).files, [a, b, gone])
    }

    func testDurationOfGIFAndVideo() async throws {
        let gif = dir.appendingPathComponent("d.gif")
        try await convert(clip, .quickGIF, to: gif)
        let gifSeconds = await mediaDuration(gif)
        let movSeconds = await mediaDuration(clip)
        XCTAssertEqual(gifSeconds ?? 0, 4, accuracy: 0.2)
        XCTAssertEqual(movSeconds ?? 0, 4, accuracy: 0.05)
        XCTAssertEqual(formatTime(8.4), "0:08")
        XCTAssertEqual(formatTime(62), "1:02")
    }

    // MARK: Editor

    @MainActor func testEditorLoadsAndExportsTrimmedClip() async throws {
        let model = EditorModel(source: clip)
        await model.load()
        XCTAssertEqual(model.duration, 4, accuracy: 0.05)
        XCTAssertEqual(model.videoSize, CGSize(width: 1441, height: 901))
        XCTAssertEqual(model.thumbnails.count, 10)
        XCTAssertNil(model.effectiveOptions.trim, "whole clip selected → no trim args")

        model.options = ExportOptions(format: .mp4, maxWidth: 480, fps: 10)
        model.trim = 1...2.5
        model.export { .init(title: "Exported", file: $0, canReveal: false) }
        let job = try XCTUnwrap(model.conversion)
        while job.isRunning { try await Task.sleep(for: .milliseconds(100)) }
        guard case .finished(let done) = job.state else { return XCTFail("export ended \(job.state)") }
        XCTAssertEqual(job.total, 1.5, accuracy: 0.01)
        XCTAssertEqual(job.encoded, 1.5, accuracy: 0.2, "progress reached the end")
        let out = done.file
        let info = try probe(out)
        XCTAssertEqual(info.codec, "h264")
        XCTAssertEqual(info.width, 480)
        XCTAssertEqual(info.duration, 1.5, accuracy: 0.15)
        XCTAssertEqual(out.lastPathComponent, "Screen Recording.mp4")
        model.stop()
    }

    @MainActor func testEditorTrashMovesSourceToTrash() throws {
        let model = EditorModel(source: clip)
        try model.trashSource()
        XCTAssertFalse(FileManager.default.fileExists(atPath: clip.path))
        model.stop()
    }

    // MARK: Recording

    func testTimelineClosesPauseGapsByClock() {
        var t = Timeline()
        let s = { (x: Double) in CMTime(seconds: x, preferredTimescale: 600) }
        XCTAssertEqual(t.map(s(10)), s(10))
        t.pause(at: s(11.5))
        XCTAssertNil(t.map(s(12)))
        t.resume(at: s(20))                            // 8.5 s paused
        XCTAssertNil(t.map(s(19.9)), "captured during the pause, delivered after it")
        XCTAssertEqual(t.map(s(21)), s(12.5))
        XCTAssertEqual(t.end(at: s(25)), s(16.5))
        t.pause(at: s(26))
        XCTAssertEqual(t.end(at: s(30)), s(17.5), "stopping while paused ends at the pause")
    }

    func testResizeHandles() {
        let r = CGRect(x: 100, y: 100, width: 200, height: 100)
        XCTAssertEqual(resized(r, handle: (1, 1), by: CGSize(width: 50, height: 20)), CGRect(x: 100, y: 100, width: 250, height: 120))
        XCTAssertEqual(resized(r, handle: (-1, 0), by: CGSize(width: 30, height: 99)), CGRect(x: 130, y: 100, width: 170, height: 100))
        // Dragging a handle past the opposite edge flips instead of going negative.
        XCTAssertEqual(resized(r, handle: (0, -1), by: CGSize(width: 0, height: 150)), CGRect(x: 100, y: 200, width: 200, height: 50))
    }

    func testToolbarSitsBelowSelectionOrInsideWhenNoRoom() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: 500, height: 48)
        XCTAssertEqual(belowSelection(CGRect(x: 400, y: 200, width: 600, height: 300), size: size, in: screen), CGPoint(x: 450, y: 520))
        XCTAssertEqual(belowSelection(screen, size: size, in: screen).y, 900 - 48 - 40)
    }

    /// Esc closes the selection overlay, through the app's real event queue. Needs Reel's Screen Recording grant.
    @MainActor func testEscCancelsSelection() async throws {
        try XCTSkipUnless(CGPreflightScreenCaptureAccess(), "Grant Reel Screen Recording access to run this test")
        Capture.shared.begin(.area)
        XCTAssertTrue(Capture.shared.isSelecting)
        for code: UInt16 in [36, 53] { // Return with nothing selected does nothing; Esc closes
            NSApp.postEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: NSApp.keyWindow?.windowNumber ?? 0,
                                             context: nil, characters: code == 36 ? "\r" : "\u{1b}", charactersIgnoringModifiers: code == 36 ? "\r" : "\u{1b}",
                                             isARepeat: false, keyCode: code)!, atStart: false)
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(Capture.shared.isSelecting, code == 36)
        }
    }

    /// Needs Screen Recording permission for Reel itself; skipped until it's granted.
    @MainActor func testRecordsScreenWithPause() async throws {
        try XCTSkipUnless(CGPreflightScreenCaptureAccess(), "Grant Reel Screen Recording access to run this test")
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let display = try XCTUnwrap(content.displays.first)
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let url = dir.appendingPathComponent("rec.mov")
        let recorder = try Recorder(filter: filter, sourceRect: CGRect(x: 0, y: 0, width: 400, height: 300),
                                    pixelSize: CGSize(width: 801, height: 600), mic: false, url: url)
        try await recorder.start()
        try await Task.sleep(for: .seconds(1))
        recorder.setPaused(true)
        try await Task.sleep(for: .seconds(1))
        recorder.setPaused(false)
        try await Task.sleep(for: .seconds(1))
        _ = try await recorder.stop()
        let info = try probe(url)
        XCTAssertEqual(info.codec, "h264")
        XCTAssertEqual(info.width, 800) // rounded down to even
        XCTAssertEqual(info.duration, 2, accuracy: 0.3) // 3 s minus the 1 s pause
    }

    /// The mic is recorded through AVCaptureSession as clean mono audio alongside the video. Needs Reel's
    /// Screen Recording and Microphone grants.
    @MainActor func testRecordsMicrophone() async throws {
        try XCTSkipUnless(CGPreflightScreenCaptureAccess() && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                          "Grant Reel Screen Recording and Microphone access to run this test")
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let display = try XCTUnwrap(content.displays.first)
        let url = dir.appendingPathComponent("mic.mov")
        let recorder = try Recorder(filter: SCContentFilter(display: display, excludingWindows: []), sourceRect: CGRect(x: 0, y: 0, width: 400, height: 300),
                                    pixelSize: CGSize(width: 800, height: 600), mic: true, url: url)
        try await recorder.start()
        try await Task.sleep(for: .seconds(1))
        XCTAssertNotNil(recorder.micLevel, "the meter has a level to show")
        try await Task.sleep(for: .seconds(1))
        _ = try await recorder.stop()

        let streams = try JSONSerialization.jsonObject(with: run("/opt/homebrew/bin/ffprobe", ["-v", "error", "-show_streams", "-of", "json", url.path])) as! [String: Any]
        let audio = try XCTUnwrap((streams["streams"] as! [[String: Any]]).first { $0["codec_type"] as? String == "audio" })
        XCTAssertEqual(audio["channels"] as? Int, 1)
        XCTAssertEqual(audio["sample_rate"] as? String, "48000")
        XCTAssertEqual(Double(audio["duration"] as? String ?? "") ?? 0, 2, accuracy: 0.4, "audio spans the recording")
        // The noise bug sat at a constant ~-10 dB RMS; a room, or speech, is far below that.
        let stats = String(decoding: try run(ffmpegPath, ["-nostats", "-i", url.path, "-vn", "-af", "astats=metadata=0", "-f", "null", "-"], stderr: true), as: UTF8.self)
        let rms = try XCTUnwrap(stats.split(separator: "\n").first { $0.contains("RMS level dB") }.flatMap { Double($0.split(separator: ":").last!.trimmingCharacters(in: .whitespaces)) })
        XCTAssertLessThan(rms, -20, "not broadband noise")
        XCTAssertGreaterThan(rms, -120, "real input, not digital silence")
    }

    /// "Show clicks": a ring drawn by Reel's click layer lands in the recording. Needs Reel's Screen Recording grant.
    @MainActor func testClickRingIsRecorded() async throws {
        try XCTSkipUnless(CGPreflightScreenCaptureAccess(), "Grant Reel Screen Recording access to run this test")
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let layer = ClickLayer(screen: screen)
        defer { layer.close() }
        let content = try await shareableContent(listing: layer.windowID)
        let rings = content.windows.filter { $0.windowID == layer.windowID }
        XCTAssertEqual(rings.count, 1, "the click layer is capturable")
        let display = try XCTUnwrap(content.displays.first { $0.displayID == screen.displayID })
        let reel = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: reel, exceptingWindows: rings)
        let url = dir.appendingPathComponent("clicks.mov")
        let scale = CGFloat(filter.pointPixelScale)
        let recorder = try Recorder(filter: filter, sourceRect: CGRect(x: 0, y: 0, width: 400, height: 300),
                                    pixelSize: CGSize(width: 400 * scale, height: 300 * scale), mic: false, url: url)
        try await recorder.start()
        try await Task.sleep(for: .seconds(0.5))
        layer.click(at: NSPoint(x: screen.frame.minX + 200, y: screen.frame.maxY - 150))
        try await Task.sleep(for: .seconds(1))
        _ = try await recorder.stop()

        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        func ringPixels(at seconds: Double) async throws -> Int {
            let (image, _) = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
            return greenPixels(image)
        }
        let before = try await ringPixels(at: 0.3)
        var after = 0
        for t in stride(from: 0.55, through: 0.9, by: 0.05) { after = max(after, try await ringPixels(at: t)) }
        XCTAssertGreaterThan(after, before + 200, "a green ring appears after the click")
    }

    private func greenPixels(_ image: CGImage) -> Int {
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let context = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return stride(from: 0, to: pixels.count, by: 4).filter { i in
            let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
            return r < 110 && g > 110 && g - r > 50 && g - b > 30 // the accent, #2F8A4F
        }.count
    }

    // MARK: Snapshots (rendered offscreen to /tmp/reel-snapshots for visual review; no screen access needed)

    @MainActor func testRenderSnapshots() async throws {
        let out = URL(fileURLWithPath: "/tmp/reel-snapshots")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let gif = dir.appendingPathComponent("checkout-bug.gif"), mp4 = dir.appendingPathComponent("onboarding-v2.mp4")
        try await convert(clip, .quickGIF, to: gif)
        try await convert(clip, .quickMP4, to: mp4)
        let recents = Recents(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        recents.add(mp4); recents.add(gif)

        try await snapshot(PopoverView(close: {}, recents: recents).padding(20), "popover", out)
        try await snapshot(ToastView(file: gif, title: "Copied", detail: "checkout-bug.gif · 1.8 MB").frame(width: 380, height: 90), "toast", out)
        let model = EditorModel(source: clip)
        await model.load()
        model.trim = 0.5...3
        model.seek(1.2)
        model.player.replaceCurrentItem(with: nil) // offscreen the preview is black anyway; with media attached, teardown stalls ~90 s on an audio HAL call
        try await snapshot(EditorView(model: model, close: {}).frame(width: 980, height: 716), "editor", out)
        model.stop()

        let session = CaptureSession(mode: .area, bounds: CGRect(x: 0, y: 0, width: 1280, height: 800))
        try await snapshot(SelectionOverlay(session: session, record: {}, cancel: {}).background(Color.white), "capture-empty", out)
        session.area = CGRect(x: 330, y: 210, width: 620, height: 380)
        try await snapshot(SelectionOverlay(session: session, record: {}, cancel: {}).background(Color.white), "capture-overlay", out)
        let job = Conversion(source: dir.appendingPathComponent("onboarding-walkthrough.mov"), options: .quickGIF)
        job.total = 42; job.encoded = 26; job.bytes = 3_100_000
        try await snapshot(ProgressWindowView(job: job, close: {}), "progress", out)
        job.state = .finished(.init(title: "Copied", file: gif, canReveal: true))
        try await snapshot(ProgressWindowView(job: job, close: {}), "progress-done", out)
        session.photo = true
        try await snapshot(SelectionOverlay(session: session, record: {}, cancel: {}).background(Color.white), "capture-photo", out)
        session.phase = .recording
        session.elapsed = 14
        session.mic = true
        try await snapshot(RecordingHUD(session: session), "recording-hud", out)
    }

    @MainActor private func snapshot(_ view: some View, _ name: String, _ dir: URL) async throws {
        try await snapshot(view, name, dir, appearance: .aqua)
        try await snapshot(view, name + "-dark", dir, appearance: .darkAqua)
    }

    @MainActor private func snapshot(_ view: some View, _ name: String, _ dir: URL, appearance: NSAppearance.Name) async throws {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -5000, y: -5000), size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        window.orderFrontRegardless() // offscreen; .task and onAppear only run in a visible window
        try await Task.sleep(for: .seconds(1.5)) // thumbnails, durations
        host.layoutSubtreeIfNeeded()
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent("\(name).png"))
        window.close()
    }

    // MARK: Helpers

    private func reelURL(preset: String, path: String) -> URL {
        var c = URLComponents(string: "reel://convert")!
        c.queryItems = [.init(name: "preset", value: preset), .init(name: "path", value: path)]
        return c.url!
    }

    private func size(_ url: URL) throws -> Int {
        try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    }

    private struct Probe { var codec: String; var width: Int; var height: Int; var frames: Int; var duration: Double; var hasAudio: Bool }

    private func probe(_ url: URL) throws -> Probe {
        let json = try run("/opt/homebrew/bin/ffprobe", ["-v", "error", "-count_packets", "-show_streams", "-show_format", "-of", "json", url.path])
        let root = try JSONSerialization.jsonObject(with: json) as! [String: Any]
        let streams = root["streams"] as! [[String: Any]]
        let video = streams.first { $0["codec_type"] as? String == "video" }!
        let format = root["format"] as! [String: Any]
        return Probe(codec: video["codec_name"] as! String, width: video["width"] as! Int, height: video["height"] as! Int,
                     frames: Int(video["nb_read_packets"] as? String ?? "") ?? 0,
                     duration: Double(format["duration"] as? String ?? "") ?? 0,
                     hasAudio: streams.contains { $0["codec_type"] as? String == "audio" })
    }

    @discardableResult
    private func run(_ tool: String, _ args: [String], stderr: Bool = false) throws -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        if stderr { p.standardError = out } else { p.standardOutput = out }
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "\(tool) \(args.joined(separator: " "))")
        return data
    }
}
