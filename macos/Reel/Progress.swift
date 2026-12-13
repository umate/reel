import AppKit
import SwiftUI

/// One ffmpeg conversion and how far it has got (docs/design/Progress Window.png). Shown in a floating
/// window for Quick Actions and the popover, and inside the editor's Export panel.
@MainActor @Observable final class Conversion {
    struct Done { let title: String; let file: URL; let canReveal: Bool }
    enum State { case running, finished(Done), failed(String), cancelled }

    let source: URL
    let options: ExportOptions
    var state = State.running
    var total: Double = 0   // seconds of output
    var encoded: Double = 0 // seconds written so far
    var bytes: Int64 = 0
    @ObservationIgnored private var started = Date()
    @ObservationIgnored private var cancelWork: (() -> Void)?

    init(source: URL, options: ExportOptions) {
        self.source = source
        self.options = options
    }

    var isRunning: Bool { if case .running = state { true } else { false } }
    var fraction: Double { total > 0 ? min(encoded / total, 1) : 0 }

    /// Seconds left, extrapolated from the pace so far; nil until there's enough to go on.
    var remaining: Double? {
        let elapsed = Date().timeIntervalSince(started)
        guard fraction > 0.03, elapsed > 1 else { return nil }
        return elapsed * (1 - fraction) / fraction
    }

    /// "→ GIF · 720px · 15fps · loop"
    var summary: String {
        var parts = ["→ " + (options.format == .webm ? "WebM" : options.format.rawValue.uppercased())]
        if let width = options.maxWidth { parts.append("\(width)px") }
        if let fps = options.fps { parts.append("\(fps)fps") }
        if options.speed != 1 { parts.append(formatSpeed(options.speed)) }
        if options.format == .gif, options.loop { parts.append("loop") }
        return parts.joined(separator: " · ")
    }

    /// Encodes to `output`, then `finish` delivers the file (copy, move, …) and says what happened.
    func run(to output: URL, then finish: @escaping @MainActor (URL) throws -> Done) async {
        started = Date()
        let work = Task {
            let length = if let trim = options.trim { trim.upperBound - trim.lowerBound } else { await mediaDuration(source) ?? 0 }
            total = length / options.speed
            try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await convert(source, options, to: output) { seconds in
                Task { @MainActor in self.progressed(seconds, output) }
            }
            return try finish(output)
        }
        cancelWork = { work.cancel() }
        do {
            state = .finished(try await work.value)
        } catch is CancellationError {
            state = .cancelled
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func cancel() { cancelWork?() }

    private func progressed(_ seconds: Double, _ output: URL) {
        guard isRunning else { return }
        encoded = seconds
        bytes = Int64((try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
}

/// Big percentage, time left and a bar; or the result once done.
struct ProgressBlock: View {
    let job: Conversion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Running: a big percentage. Done or failed: the outcome at the size of the file size beside it.
            HStack(alignment: job.isRunning ? .lastTextBaseline : .firstTextBaseline) {
                Text(headline).font(.serif(job.isRunning ? 52 : 20)).foregroundStyle(isFailed ? Color.accent : Color.ink)
                    .monospacedDigit().lineLimit(1).fixedSize()
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(subhead).font(.serif(20)).foregroundStyle(Color.ink)
                    Text(detail).font(.system(size: 11, design: .monospaced)).foregroundStyle(Color.muted)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.card)
                    Capsule().fill(LinearGradient(colors: [.accent, .lime], startPoint: .leading, endPoint: .trailing))
                        .frame(width: geo.size.width * (isFailed ? 0 : job.isRunning ? job.fraction : 1))
                }
            }
            .frame(height: 8)
            .animation(.linear(duration: 0.3), value: job.fraction)
            if case .failed(let message) = job.state {
                Text(message).font(.system(size: 11)).foregroundStyle(Color.accent).lineLimit(3)
            }
        }
    }

    private var isFailed: Bool { if case .failed = job.state { true } else { false } }

    private var headline: String {
        switch job.state {
        case .running, .cancelled: "\(Int(job.fraction * 100))%"
        case .finished(let done): done.title
        case .failed: "Failed"
        }
    }

    private var subhead: String {
        switch job.state {
        case .finished(let done): fileSize(done.file)
        case .failed: ""
        default:
            if let left = job.remaining { left < 60 ? "about \(Int(left.rounded(.up)))s left" : "about \(Int((left / 60).rounded(.up))) min left" }
            else { "starting…" }
        }
    }

    private var detail: String {
        switch job.state {
        case .finished(let done): done.file.lastPathComponent
        case .failed: ""
        default:
            "\(formatTime(job.encoded)) of \(formatTime(job.total))"
                + (job.bytes > 0 ? " · " + ByteCountFormatter.string(fromByteCount: job.bytes, countStyle: .file) + " so far" : "")
        }
    }
}

/// The floating "Converting" window for Quick Actions and the popover. One per file, stacked top-right.
@MainActor final class ProgressWindow: NSObject, NSWindowDelegate {
    private static var open: [ProgressWindow] = []
    private let job: Conversion
    private let panel: NSPanel

    init(_ job: Conversion) {
        self.job = job
        panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        super.init()
        panel.title = "Converting"
        panel.titlebarAppearsTransparent = true
        panel.backgroundColor = NSColor(Color.paper)
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: ProgressWindowView(job: job) { [weak panel] in panel?.close() })
        let size = panel.contentView!.fittingSize
        panel.setContentSize(size)
        if let area = NSScreen.main?.visibleFrame {
            let height = panel.frame.height
            panel.setFrameOrigin(NSPoint(x: area.maxX - panel.frame.width - 16,
                                         y: area.maxY - 16 - height - CGFloat(Self.open.count) * (height + 12)))
        }
        Self.open.append(self)
        panel.orderFrontRegardless()
    }

    /// Call once `job.run` returns: shows the result and closes itself a little later when all went well.
    func finished() {
        switch job.state {
        case .finished:
            panel.title = "Done"
            Task {
                try? await Task.sleep(for: .seconds(6))
                panel.close()
            }
        case .failed: panel.title = "Couldn't convert"
        case .running, .cancelled: panel.close()
        }
    }

    // Closing the window stops the conversion.
    func windowWillClose(_ notification: Notification) {
        job.cancel()
        Self.open.removeAll { $0 === self }
    }
}

struct ProgressWindowView: View {
    let job: Conversion
    var close: () -> Void
    @AppStorage("copyWhenDone") private var copyWhenDone = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(job.source.lastPathComponent).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.ink)
                .lineLimit(1).truncationMode(.middle)
            Text(job.summary).font(.system(size: 12)).foregroundStyle(Color.muted).padding(.top, 3)
            ProgressBlock(job: job).padding(.top, 16)
            HStack {
                if job.isRunning {
                    Toggle("Copy when done", isOn: $copyWhenDone).toggleStyle(CheckboxStyle())
                    Spacer()
                    Button("Cancel", action: close).buttonStyle(SmallButtonStyle())
                } else {
                    Spacer()
                    if case .finished(let done) = job.state, done.canReveal {
                        Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([done.file]) }.buttonStyle(SmallButtonStyle())
                    }
                    Button("Close", action: close).buttonStyle(SmallButtonStyle())
                }
            }
            .padding(.top, 18)
        }
        .padding(.horizontal, 22).padding(.top, 6).padding(.bottom, 20)
        .frame(width: 400)
        .background(Color.paper)
    }
}

private struct SmallButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 16).frame(height: 30)
            .contentShape(Rectangle())
            .modifier(Raised(pressed: configuration.isPressed))
    }
}

/// Accent square with a white tick, as in the design.
struct CheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 4, style: .circular)
                    .fill(configuration.isOn ? Color.accent : Color.surface)
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .circular).strokeBorder(configuration.isOn ? Color.clear : Color.line))
                    .overlay {
                        if configuration.isOn { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white) }
                    }
                    .frame(width: 16, height: 16)
                configuration.label.font(.system(size: 13)).foregroundStyle(Color.ink)
            }
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}
