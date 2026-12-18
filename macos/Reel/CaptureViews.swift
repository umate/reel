import AVFoundation
import SwiftUI

/// Full-screen overlay (Screen-1 while selecting, Screen-2 while recording).
struct SelectionOverlay: View {
    @Bindable var session: CaptureSession
    var record: () -> Void
    var cancel: () -> Void

    private enum Drag { case create(CGPoint), move(CGRect), resize((dx: Int, dy: Int), CGRect) }
    @State private var drag: Drag?
    @State private var showStopHint = true
    @State private var toolbarSize = CGSize(width: 520, height: 48)

    var body: some View {
        ZStack(alignment: .topLeading) {
            dim
            if session.phase == .selecting, session.mode == .window, let hovered = session.hoveredWindow, hovered != session.pickedWindow {
                Rectangle().fill(Color.accent.opacity(0.12))
                    .overlay(Rectangle().stroke(Color.accent.opacity(0.6), lineWidth: 1.5))
                    .frame(width: hovered.frame.width, height: hovered.frame.height)
                    .offset(x: hovered.frame.minX, y: hovered.frame.minY)
            }
            if let selection = session.selection {
                Rectangle().stroke(Color.accent, lineWidth: 1.5)
                    .frame(width: selection.width, height: selection.height)
                    .offset(x: selection.minX, y: selection.minY)
                if session.phase == .selecting, session.mode == .area {
                    handles(selection)
                    sizeLabel(selection)
                } else if session.phase == .recording, showStopHint {
                    Text("\(Hotkeys.stop.label) to stop")
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(Color.paper)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.ink.opacity(0.75), in: RoundedRectangle(cornerRadius: 5))
                        .offset(x: max(selection.maxX - 150, 8), y: max(selection.minY + 14, 8))
                        .task { try? await Task.sleep(for: .seconds(3)); showStopHint = false }
                }
            } else if session.phase == .selecting {
                hint(session.mode == .window ? "Click a window to record it" : "Drag to select an area")
            }
            // Before anything is selected the toolbar waits at the bottom, so modes can still be switched.
            if session.phase == .selecting { toolbar }
        }
        .frame(width: session.bounds.width, height: session.bounds.height, alignment: .topLeading)
        .contentShape(Rectangle())
        .pointerStyle(session.phase == .selecting && session.mode == .area ? .rectSelection : nil)
        .gesture(DragGesture(minimumDistance: 0).onChanged(dragChanged).onEnded { _ in dragEnded() })
        .onContinuousHover { phase in
            guard session.mode == .window, case .active(let point) = phase else { return }
            // Over the toolbar, don't highlight the window underneath it.
            session.hoveredWindow = toolbarFrame.contains(point) ? nil : session.windows.first { $0.frame.contains(point) }
        }
    }

    /// Darkens everything except the selection.
    private var dim: some View {
        Path { path in
            path.addRect(session.bounds)
            if let selection = session.selection { path.addRect(selection) }
        }
        .fill(Color.black.opacity(session.phase == .selecting ? 0.35 : 0.15), style: FillStyle(eoFill: true))
    }

    private func dragChanged(_ g: DragGesture.Value) {
        guard session.phase == .selecting else { return }
        switch session.mode {
        case .window:
            if drag == nil, !toolbarFrame.contains(g.startLocation) { session.pickedWindow = session.windows.first { $0.frame.contains(g.startLocation) } }
            drag = .create(g.startLocation)
        case .area:
            if drag == nil {
                let r = session.area
                if let h = handle(at: g.startLocation, in: r) { drag = .resize(h, r) }
                else if r.contains(g.startLocation), session.selection != nil { drag = .move(r) }
                else { drag = .create(g.startLocation) }
            }
            switch drag {
            case .create(let start):
                session.area = CGRect(x: min(start.x, g.location.x), y: min(start.y, g.location.y),
                                      width: abs(g.location.x - start.x), height: abs(g.location.y - start.y))
            case .move(let r):
                var moved = r.offsetBy(dx: g.translation.width, dy: g.translation.height)
                moved.origin.x = min(max(moved.minX, 0), session.bounds.width - moved.width)
                moved.origin.y = min(max(moved.minY, 0), session.bounds.height - moved.height)
                session.area = moved
            case .resize(let h, let r):
                session.area = resized(r, handle: h, by: g.translation).intersection(session.bounds)
            case nil:
                break
            }
        }
    }

    private func dragEnded() { drag = nil }

    private static let handlePositions: [(dx: Int, dy: Int)] = [(-1, -1), (0, -1), (1, -1), (-1, 0), (1, 0), (-1, 1), (0, 1), (1, 1)]

    private func point(_ h: (dx: Int, dy: Int), _ r: CGRect) -> CGPoint {
        CGPoint(x: r.midX + CGFloat(h.dx) * r.width / 2, y: r.midY + CGFloat(h.dy) * r.height / 2)
    }

    private func handle(at p: CGPoint, in r: CGRect) -> (dx: Int, dy: Int)? {
        Self.handlePositions.first { h in
            let c = point(h, r)
            return abs(c.x - p.x) <= 8 && abs(c.y - p.y) <= 8
        }
    }

    private func handles(_ r: CGRect) -> some View {
        ForEach(Self.handlePositions.indices, id: \.self) { i in
            let c = point(Self.handlePositions[i], r)
            RoundedRectangle(cornerRadius: 2).fill(.white)
                .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.accent, lineWidth: 1.5))
                .frame(width: 10, height: 10)
                .offset(x: c.x - 5, y: c.y - 5)
        }
    }

    private func sizeLabel(_ r: CGRect) -> some View {
        Text(verbatim: "\(Int(r.width)) × \(Int(r.height))")
            .font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(Color.paper)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Color.ink, in: RoundedRectangle(cornerRadius: 6))
            .offset(x: r.minX, y: max(r.minY - 34, 4))
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
            .frame(width: session.bounds.width, height: session.bounds.height)
            .allowsHitTesting(false)
    }

    private var toolbarFrame: CGRect {
        CGRect(origin: belowSelection(session.selection ?? session.bounds, size: toolbarSize, in: session.bounds), size: toolbarSize)
    }

    private var toolbar: some View {
        CaptureToolbar(session: session, record: record, cancel: cancel)
            .onGeometryChange(for: CGSize.self, of: \.size) { toolbarSize = $0 }
            .offset(x: toolbarFrame.minX, y: toolbarFrame.minY)
    }
}

/// Mode switch, mic, show clicks, Record, close (Screen-1).
private struct CaptureToolbar: View {
    @Bindable var session: CaptureSession
    var record: () -> Void
    var cancel: () -> Void
    private let mics = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio,
                                                        position: .unspecified).devices

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(CaptureMode.allCases, id: \.self) { mode in
                    Button { session.mode = mode } label: {
                        Image(systemName: mode.icon).font(.system(size: 13)).frame(width: 34, height: 28)
                    }
                    .buttonStyle(RaisedButtonStyle(kind: session.mode == mode ? .selected : .plain, radius: 6))
                    .help(mode.title)
                }
            }

            divider
            HStack(spacing: 6) {
                ForEach([true, false], id: \.self) { photo in
                    Button { session.photo = photo } label: {
                        Label(photo ? "Photo" : "Video", systemImage: photo ? "camera" : "video")
                            .font(.system(size: 13)).padding(.horizontal, 10).frame(height: 32)
                    }
                    .buttonStyle(RaisedButtonStyle(kind: session.photo == photo ? .selected : .plain))
                }
            }
            divider
            if !session.photo {
                micButton
                Toggle("Show clicks", isOn: $session.showClicks).toggleStyle(CheckboxStyle())
                    .padding(.horizontal, 8).frame(height: 32)
                divider
            }

            Button(action: record) {
                HStack(spacing: 6) {
                    if session.photo {
                        Image(systemName: "camera.fill").font(.system(size: 11))
                    } else {
                        Circle().fill(.white).frame(width: 7, height: 7)
                    }
                    Text(session.photo ? "Capture" : "Record").font(.system(size: 13, weight: .semibold))
                    Image(systemName: "return").font(.system(size: 11)).opacity(0.8)
                }
                .padding(.horizontal, 14).frame(height: 32)
            }
            .buttonStyle(RaisedButtonStyle(kind: .primary))
            .disabled(session.selection == nil)

            Button(action: cancel) {
                Image(systemName: "xmark").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.muted)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(6).padding(.bottom, 2) // room for the raised edges
        .background(Color.paper, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.card))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
        .fixedSize()
    }

    private var divider: some View { Rectangle().fill(Color.card).frame(width: 1, height: 22).padding(.horizontal, 4) }

    private var micButton: some View {
        let picked = session.micID.flatMap { id in mics.first { $0.uniqueID == id } } // nil: unplugged or never picked
        let name = (picked ?? microphone(nil))?.localizedName.replacingOccurrences(of: " Microphone", with: " Mic") ?? "Microphone"
        return HStack(spacing: 0) {
            Button { session.mic.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: session.mic ? "mic" : "mic.slash").font(.system(size: 13))
                    Text(name).font(.system(size: 13))
                }
                .padding(.leading, 10).padding(.trailing, 8).frame(height: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Rectangle().fill(Color.line).frame(width: 1, height: 18)
            Menu {
                Picker("Microphone", selection: Binding(
                    get: { session.mic ? picked?.uniqueID ?? "" : "off" },
                    set: {
                        session.mic = $0 != "off"
                        if session.mic { session.micID = $0.isEmpty ? nil : $0 }
                    })) {
                    Text("System default · \(microphone(nil)?.localizedName ?? "none")").tag("")
                    Divider()
                    ForEach(mics, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                    Divider()
                    Text("No microphone").tag("off")
                }
                .pickerStyle(.inline).labelsHidden()
            } label: {
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .padding(.horizontal, 8).frame(height: 32).contentShape(Rectangle())
            .help("Choose microphone")
        }
        .modifier(Raised(kind: session.mic ? .selected : .plain))
    }
}

/// Timer, mic, pause, stop (Screen-2).
struct RecordingHUD: View {
    @Bindable var session: CaptureSession

    var body: some View {
        HStack(spacing: 14) {
            Circle().fill(Color.accent).frame(width: 9, height: 9)
                .opacity(session.isPaused ? 0.3 : 1)
            Text(formatTime(session.elapsed)).font(.serif(28)).foregroundStyle(Color.ink).monospacedDigit()
                .frame(minWidth: 52, alignment: .leading)
            Rectangle().fill(Color.card).frame(width: 1, height: 22)
            Button { Capture.shared.toggleMic() } label: {
                Group {
                    if session.mic && !session.micMuted {
                        LevelMeter(level: session.micLevel)
                    } else {
                        Image(systemName: "mic.slash").font(.system(size: 14)).foregroundStyle(Color.muted)
                    }
                }
                .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!session.mic)
            .help(session.mic ? "Mute microphone" : "Microphone was off when recording started")
            Button { Capture.shared.togglePause() } label: {
                Image(systemName: session.isPaused ? "play" : "pause").font(.system(size: 14))
                    .foregroundStyle(Color.muted).frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { Task { await Capture.shared.stop() } } label: {
                RoundedRectangle(cornerRadius: 2).fill(Color.paper).frame(width: 11, height: 11)
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(RaisedButtonStyle(kind: .dark, radius: 17))
        }
        .padding(.leading, 18).padding(.trailing, 7).padding(.vertical, 7)
        .background(Color.paper, in: Capsule())
        .overlay(Capsule().stroke(Color.card))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
        .padding(16) // room for the shadow inside the panel
    }
}

/// Five bars that light up with the mic level, so you can see you're being heard (and spot noise).
struct LevelMeter: View {
    let level: Float // dBFS

    var body: some View {
        let lit = Int(((level + 50) / 50 * 5).rounded()) // -50 dB … 0 dB → 0 … 5 bars
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<5) { i in
                RoundedRectangle(cornerRadius: 1, style: .circular)
                    .fill(i < lit ? Color.accent : Color.line)
                    .frame(width: 3, height: 6 + CGFloat(i) * 3)
            }
        }
        .animation(.easeOut(duration: 0.1), value: lit)
        .accessibilityLabel("Microphone level")
    }
}

/// Accent rings where the user clicks while recording ("Show clicks"). A click-through window of its own,
/// so the capture can include it while leaving the rest of Reel's UI out.
@MainActor final class ClickLayer {
    private let panel: NSPanel
    private let clicks = Clicks()
    private var monitor: Any?

    var windowID: CGWindowID { CGWindowID(panel.windowNumber) }

    init(screen: NSScreen) {
        panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: ClickRings(clicks: clicks))
        panel.setFrame(screen.frame, display: true)
        panel.orderFrontRegardless()
        // Clicks in other apps; watching the mouse (unlike the keyboard) needs no permission.
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.click(at: NSEvent.mouseLocation) }
        }
    }

    /// Shows a ring at `point`, in AppKit screen coordinates.
    func click(at point: NSPoint) {
        let frame = panel.frame
        clicks.add(CGPoint(x: point.x - frame.minX, y: frame.maxY - point.y))
    }

    func close() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        panel.close()
    }
}

@MainActor @Observable private final class Clicks {
    struct Click: Identifiable { let id = UUID(); let point: CGPoint }
    var all: [Click] = []

    func add(_ point: CGPoint) {
        let click = Click(point: point)
        all.append(click)
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            all.removeAll { $0.id == click.id }
        }
    }
}

private struct ClickRings: View {
    let clicks: Clicks

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(clicks.all) { ClickRing().position($0.point) }
        }
        .ignoresSafeArea()
    }
}

/// Grows from the click point and fades out.
private struct ClickRing: View {
    @State private var grown = false
    @State private var faded = false

    var body: some View {
        Circle().fill(Color.accent.opacity(0.25))
            .overlay(Circle().stroke(Color.accent, lineWidth: 3))
            .frame(width: 44, height: 44)
            .scaleEffect(grown ? 1 : 0.3)
            .opacity(faded ? 0 : 1)
            .onAppear {
                withAnimation(.easeOut(duration: 0.4)) { grown = true }
                withAnimation(.easeIn(duration: 0.3).delay(0.3)) { faded = true }
            }
    }
}
