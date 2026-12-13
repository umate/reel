import AVKit
import SwiftUI

/// Screen-3: preview and trimmer on the left, Export panel on the right.
struct EditorView: View {
    @Bindable var model: EditorModel
    var close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Divider().overlay(Color.divider)
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 16) {
                    PlayerView(player: model.player)
                        .padding(14)
                        .background(Color.card, in: RoundedRectangle(cornerRadius: 12))
                    controls
                    Trimmer(model: model)
                    Spacer(minLength: 0)
                }
                .padding(22)
                Divider().overlay(Color.divider)
                ExportPanel(model: model)
                    .frame(width: 300)
                    .background(Color.panel)
            }
        }
        .background(Color.paper)
        .ignoresSafeArea()
    }

    private var titleBar: some View {
        ZStack {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(model.source.deletingPathExtension().lastPathComponent)
                    .font(.serif(20)).foregroundStyle(Color.ink).lineLimit(1).truncationMode(.middle)
                if model.duration > 0 {
                    Text(verbatim: "· \(Int(model.videoSize.width))×\(Int(model.videoSize.height)) · \(formatTime(model.duration))")
                        .font(.system(size: 12)).foregroundStyle(Color.muted).fixedSize()
                }
            }
            .padding(.horizontal, 90)
            HStack {
                Spacer()
                Button {
                    do { try model.trashSource(); close() } catch { Toast.failed("Couldn't move to Trash", error.localizedDescription) }
                } label: {
                    Image(systemName: "trash").font(.system(size: 13)).foregroundStyle(Color.muted)
                }
                .buttonStyle(.plain)
                .help("Move recording to Trash")
            }
            .padding(.horizontal, 18)
        }
        .frame(height: 52)
    }

    private var controls: some View {
        HStack(alignment: .center, spacing: 14) {
            Button(action: model.togglePlay) {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 12))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(RaisedButtonStyle(kind: .dark, radius: 17))
            .keyboardShortcut(.space, modifiers: [])
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(formatTenths(model.currentTime)).font(.serif(28)).foregroundStyle(Color.ink).monospacedDigit()
                Text("/ \(formatTime(model.duration))").font(.system(size: 12)).foregroundStyle(Color.muted)
            }
            Spacer()
            Label("\(formatTime(model.trim.lowerBound)) – \(formatTime(model.trim.upperBound)) · \(Int((model.trim.upperBound - model.trim.lowerBound).rounded()))s",
                  systemImage: "scissors")
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .modifier(Raised(kind: .soft))
        }
    }
}

/// Filmstrip with draggable in/out handles and a playhead. Dragging the strip itself scrubs.
private struct Trimmer: View {
    @Bindable var model: EditorModel
    private let height: CGFloat = 56
    private let handle: CGFloat = 9
    private let minLength = 0.5 // seconds

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geo in
                let w = geo.size.width
                let x = { (t: Double) in model.duration > 0 ? CGFloat(t / model.duration) * w : 0 }
                let time = { (px: CGFloat) in min(max(Double(px / w) * model.duration, 0), model.duration) }
                let lo = x(model.trim.lowerBound), hi = x(model.trim.upperBound)

                ZStack(alignment: .leading) {
                    HStack(spacing: 1) {
                        ForEach(Array(model.thumbnails.enumerated()), id: \.offset) { _, image in
                            Image(nsImage: image).resizable().scaledToFill()
                                .frame(width: max(w / CGFloat(max(model.thumbnails.count, 1)) - 1, 0), height: height).clipped()
                        }
                    }
                    .frame(width: w, height: height, alignment: .leading)
                    .background(Color.card)
                    // Outside the trim: dimmed. Inside: lime tint with an accent frame.
                    Rectangle().fill(Color.stripDim.opacity(0.85)).frame(width: lo)
                    Rectangle().fill(Color.stripDim.opacity(0.85)).frame(width: max(w - hi, 0)).offset(x: hi)
                    Rectangle().fill(Color.highlight.opacity(0.55))
                        .overlay(Rectangle().stroke(Color.lime, lineWidth: 1.5))
                        .frame(width: max(hi - lo, 0)).offset(x: lo)
                    Rectangle().fill(Color.ink).frame(width: 2).offset(x: x(model.currentTime) - 1)
                    trimHandle.offset(x: lo - handle / 2)
                        .gesture(DragGesture(coordinateSpace: .named("strip")).onChanged { g in
                            model.trim = min(time(g.location.x), model.trim.upperBound - minLength)...model.trim.upperBound
                            model.seek(model.trim.lowerBound)
                        })
                    trimHandle.offset(x: hi - handle / 2)
                        .gesture(DragGesture(coordinateSpace: .named("strip")).onChanged { g in
                            model.trim = model.trim.lowerBound...max(time(g.location.x), model.trim.lowerBound + minLength)
                            model.seek(model.trim.upperBound)
                        })
                }
                .frame(width: w, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
                .coordinateSpace(name: "strip")
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in model.seek(time(g.location.x)) })
            }
            .frame(height: height)

            HStack {
                ForEach(0..<8) { i in
                    Text(formatTime(model.duration * Double(i) / 7)).font(.system(size: 10, design: .monospaced)).foregroundStyle(Color.muted)
                    if i < 7 { Spacer(minLength: 0) }
                }
            }
        }
    }

    private var trimHandle: some View {
        RoundedRectangle(cornerRadius: 2).fill(Color.accent).frame(width: handle, height: height)
            .contentShape(Rectangle().inset(by: -6))
    }
}

private struct ExportPanel: View {
    @Bindable var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Export").font(.serif(30)).foregroundStyle(Color.ink).padding(.bottom, 4)

            section("Format") {
                Segmented(options: Format.allCases, selection: $model.options.format) { $0 == .webm ? "WebM" : $0.rawValue.uppercased() }
            }
            section("Width") {
                Segmented(options: [480, 720, 1080], selection: Binding($model.options.maxWidth, default: 720)) { "\($0)" }
            }
            section("Frame rate") {
                Segmented(options: [10, 15, 24, 30], selection: Binding($model.options.fps, default: 15)) { "\($0)" }
            }
            section("Speed", value: formatSpeed(model.options.speed)) {
                let stops = ExportOptions.speeds
                VStack(spacing: 4) {
                    Slider(value: Binding(get: { Double(stops.firstIndex(of: model.options.speed) ?? 2) },
                                          set: { model.options.speed = stops[Int($0.rounded())] }),
                           in: 0...Double(stops.count - 1), step: 1)
                        .tint(Color.accent).controlSize(.small)
                    GeometryReader { geo in // each label centred under its tick (ticks sit ~5pt in from the ends)
                        ForEach(stops.indices, id: \.self) { i in
                            Text(formatSpeed(stops[i]).dropLast()).font(.system(size: 10, design: .monospaced)).foregroundStyle(Color.muted)
                                .fixedSize()
                                .position(x: 5 + (geo.size.width - 10) * CGFloat(i) / CGFloat(stops.count - 1), y: 6)
                        }
                    }
                    .frame(height: 12)
                }
            }
            section("Quality") {
                Slider(value: $model.options.quality, in: 0...1).tint(Color.accent).controlSize(.small)
            }
            if model.options.format == .gif {
                HStack {
                    Text("Loop forever").font(.system(size: 13)).foregroundStyle(Color.ink)
                    Spacer()
                    Toggle("Loop forever", isOn: $model.options.loop).toggleStyle(RaisedSwitchStyle())
                }
                .padding(.top, 20)
            }

            Spacer(minLength: 16)

            if let job = model.conversion {
                ProgressBlock(job: job)
                if case .finished(let done) = job.state, done.canReveal {
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([done.file]) }
                        .buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.accent).padding(.top, 8)
                }
            }

            if model.conversion?.isRunning == true {
                Button("Cancel", action: model.cancelExport)
                    .buttonStyle(PanelButtonStyle(filled: false))
                    .padding(.top, 14)
            } else {
            HStack(spacing: 8) {
                Button("Save…", action: model.save)
                    .buttonStyle(PanelButtonStyle(filled: false))
                Button(action: model.copy) {
                    Label("Copy \(model.options.format == .webm ? "WebM" : model.options.format.rawValue.uppercased())", systemImage: "doc.on.doc")
                }
                .buttonStyle(PanelButtonStyle(filled: true))
                .keyboardShortcut("c", modifiers: .command)
            }
            .padding(.top, 14)
            }
        }
        .padding(22)
    }

    private func section(_ title: String, value: String? = nil, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title.uppercased()).font(.system(size: 10, weight: .semibold)).kerning(1).foregroundStyle(Color.muted)
                Spacer()
                if let value { Text(value).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.ink) }
            }
            content()
        }
        .padding(.top, 20)
    }
}

/// The design's option row: separate raised buttons, the selected one lime.
private struct Segmented<T: Hashable>: View {
    let options: [T]
    @Binding var selection: T
    let label: (T) -> String

    var body: some View {
        HStack(spacing: 8) {
            ForEach(options, id: \.self) { option in
                Button { selection = option } label: {
                    Text(label(option))
                        .font(.system(size: 12, weight: option == selection ? .semibold : .regular))
                        .frame(maxWidth: .infinity).frame(height: 28)
                }
                .buttonStyle(RaisedButtonStyle(kind: option == selection ? .selected : .plain))
            }
        }
        .padding(.bottom, 2) // room for the raised edge
    }
}

private struct PanelButtonStyle: ButtonStyle {
    let filled: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .frame(maxWidth: .infinity).frame(height: 36)
            .contentShape(Rectangle())
            .modifier(Raised(kind: filled ? .primary : .plain, pressed: configuration.isPressed))
            .opacity(isEnabled ? 1 : 0.5)
    }
}

private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}
}

extension Binding {
    /// Edit an optional setting through a control that always has a value.
    init(_ source: Binding<Value?>, default value: Value) {
        self.init(get: { source.wrappedValue ?? value }, set: { source.wrappedValue = $0 })
    }
}

/// 0.75 → "0.75×", 2 → "2×"
func formatSpeed(_ speed: Double) -> String {
    (speed == speed.rounded() ? "\(Int(speed))" : "\(speed)") + "×"
}

func formatTenths(_ seconds: Double) -> String {
    let tenths = Int((seconds * 10).rounded())
    return "\(tenths / 600):" + String(format: "%02d.%d", tenths / 10 % 60, tenths % 10)
}
