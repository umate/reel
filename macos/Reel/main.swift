import AppKit
import UniformTypeIdentifiers

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBar: MenuBar?

    func applicationDidFinishLaunching(_ notification: Notification) {
        applyAppearance()
        menuBar = MenuBar()
        Hotkeys.register()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard let request = QuickActionRequest(url) else { continue }
            switch request.action {
            case .convert(let options): Task { await quickConvert(request.file, options) }
            case .edit: Editor.open(request.file)
            }
        }
    }
}

/// `reel://convert?preset=gif&path=/x.mov`, sent by the Quick Action extensions.
/// Any app can open this URL, so only accept a known preset and an existing video file.
struct QuickActionRequest {
    enum Action: Equatable { case convert(ExportOptions), edit }
    let file: URL
    let action: Action

    init?(_ url: URL) {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        guard url.scheme == "reel", url.host == "convert", let path = value("path") else { return nil }
        switch value("preset") {
        case "gif": action = .convert(.quickGIF)
        case "mp4": action = .convert(.quickMP4)
        case "trim": action = .edit
        default: return nil
        }
        file = URL(fileURLWithPath: path)
        guard isVideo(file) else { return nil }
    }
}

func isVideo(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)?.conforms(to: .movie) == true
}

/// Convert next to the original, copy the result, show the toast.
/// Converts next to the input, showing a progress window; copies the result unless "Copy when done" is off.
@MainActor func quickConvert(_ input: URL, _ options: ExportOptions) async {
    let job = Conversion(source: input, options: options)
    let window = ProgressWindow(job)
    await job.run(to: freeURL(next: input, format: options.format)) { output in
        Recents.shared.add(output)
        guard UserDefaults.standard.object(forKey: "copyWhenDone") as? Bool ?? true else {
            return .init(title: "Saved", file: output, canReveal: true)
        }
        copyToPasteboard(output)
        return .init(title: "Copied", file: output, canReveal: true)
    }
    window.finished()
}

/// Brings Reel to the front. The plain `NSApp.activate()` is only a request since macOS 14 and is refused
/// while another app is in use (e.g. after a global hotkey), leaving our window behind it. The deprecated
/// form still takes effect; checked by recording, opening the editor and reading its window state.
@MainActor func activateReel() {
    NSApp.activate(ignoringOtherApps: true)
}

func copyToPasteboard(_ file: URL) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.writeObjects([file as NSURL])
    // Screenshots also carry the image itself, for apps that only paste images.
    if file.pathExtension == "png", let data = try? Data(contentsOf: file) {
        NSPasteboard.general.pasteboardItems?.first?.setData(data, forType: .png)
    }
}

MainActor.assumeIsolated {
    let delegate = AppDelegate()
    NSApplication.shared.delegate = delegate
    NSApplication.shared.run()
}
