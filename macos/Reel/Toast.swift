import AppKit
import QuickLookThumbnailing
import SwiftUI

/// The "Copied · Reveal" card in the top-right corner (Screen-4). Replaces system notifications.
@MainActor enum Toast {
    private static var panel: NSPanel?
    private static var hideTask: Task<Void, Never>?

    static func done(_ title: String, _ file: URL) { show(ToastView(file: file, title: title, detail: "\(file.lastPathComponent) · \(fileSize(file))")) }
    static func failed(_ title: String, _ detail: String) { show(ToastView(file: nil, title: title, detail: detail)) }

    private static func show(_ view: ToastView) {
        panel?.close()
        let size = NSSize(width: 372, height: 76)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isReleasedWhenClosed = false // Swift owns it; AppKit releasing too would over-release
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false // the SwiftUI card draws its own
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: view)
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.maxX - size.width - 8, y: screen.maxY - size.height - 4))
        }
        panel.orderFrontRegardless()
        self.panel = panel

        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { panel.close() }
        }
    }
}

struct ToastView: View {
    let file: URL?
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 12) {
            if let file {
                Thumbnail(file: file).frame(width: 56, height: 40)
            } else {
                Image(systemName: "exclamationmark.circle").font(.system(size: 22)).foregroundStyle(Color.accent)
                    .frame(width: 40, height: 40)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.ink)
                    if file != nil { Text("just now").font(.system(size: 11)).foregroundStyle(Color.muted) }
                }
                Text(detail).font(.system(size: 12)).foregroundStyle(Color.muted)
                    .lineLimit(file == nil ? 2 : 1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if let file {
                Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    .buttonStyle(CardButtonStyle())
            }
        }
        .padding(.horizontal, 14)
        .frame(width: 356, height: 60)
        .background(Color.paper, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.card))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.ink)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .modifier(Raised(radius: 7, pressed: configuration.isPressed))
    }
}

/// QuickLook thumbnail of a video or GIF, rounded like the design's swatches.
struct Thumbnail: View {
    let file: URL
    @State private var image: NSImage?

    var body: some View {
        RoundedRectangle(cornerRadius: 6).fill(Color.card)
            .overlay { if let image { Image(nsImage: image).resizable().scaledToFill() } }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .task(id: file) {
                let request = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: 112, height: 80),
                                                           scale: 2, representationTypes: .thumbnail)
                image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
            }
    }
}

func fileSize(_ url: URL) -> String {
    let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
}
