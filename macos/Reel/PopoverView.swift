import AppKit
import SwiftUI

/// The menu bar popover (Screen.png).
struct PopoverView: View {
    var close: () -> Void
    var recents = Recents.shared
    @State private var dropTargeted = false
    @AppStorage("appearance") private var appearance = "system"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                Image("Wordmark").resizable().scaledToFit().frame(height: 30) // light / dark variants in the asset catalog
                    .accessibilityLabel("Reel")
                Spacer()
                Menu {
                    Picker("Appearance", selection: $appearance) {
                        Text("System").tag("system")
                        Text("Light").tag("light")
                        Text("Dark").tag("dark")
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Button("Quit Reel") { NSApp.terminate(nil) }.keyboardShortcut("q")
                } label: {
                    Image(systemName: "gearshape").font(.system(size: 14)).foregroundStyle(Color.muted)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Settings")
                .onChange(of: appearance) { applyAppearance() }
            }
            .padding(.bottom, 14)

            HStack(spacing: 8) {
                ModeCard(icon: "camera.viewfinder", title: "Screenshot", shortcut: Hotkeys.screenshot.label) {
                    close(); Capture.shared.begin(.area, photo: true)
                }
                ForEach(CaptureMode.allCases, id: \.self) { mode in
                    ModeCard(icon: mode.icon, title: mode.title, shortcut: Hotkeys.label(mode)) { close(); Capture.shared.begin(mode) }
                }
            }
            .padding(.bottom, 12)

            convertCard

            if !recents.visible.isEmpty {
                Text("Recent").font(.serif(20)).foregroundStyle(Color.ink)
                    .padding(.top, 20).padding(.bottom, 6)
                ForEach(recents.visible, id: \.self) { file in
                    Button { NSWorkspace.shared.activateFileViewerSelecting([file]) } label: { RecentRow(file: file) }
                        .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
        .background(Color.paper, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.card))
        .background { Button("", action: openFile).keyboardShortcut("o", modifiers: .command).hidden() }
    }

    private var convertCard: some View {
        Button(action: openFile) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.to.line").font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.ink)
                    .frame(width: 32, height: 32)
                    .background(Color.card, in: RoundedRectangle(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Convert a file").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.ink)
                    Text("Drop a .mov here or press ⌘O").font(.system(size: 12)).foregroundStyle(Color.muted)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
        }
        .buttonStyle(RaisedButtonStyle(kind: dropTargeted ? .soft : .plain, radius: 10))
        .dropDestination(for: URL.self) { urls, _ in
            let videos = urls.filter(isVideo)
            for url in videos { Task { await quickConvert(url, .quickMP4) } }
            return !videos.isEmpty
        } isTargeted: { dropTargeted = $0 }
    }

    private func openFile() {
        close()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie]
        panel.allowsMultipleSelection = true
        activateReel()
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { Task { await quickConvert(url, .quickMP4) } }
    }
}

/// Screenshot / Area / Window buttons with their shortcuts. Hover highlights like the design's selected card.
private struct ModeCard: View {
    let icon: String
    let title: String
    let shortcut: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                Image(systemName: icon).font(.system(size: 15))
                    .foregroundStyle(hovered ? Color.accent : Color.ink)
                    .frame(height: 20).padding(.bottom, 8)
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.ink)
                Text(shortcut).font(.system(size: 11)).foregroundStyle(Color.muted)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(RaisedButtonStyle(kind: hovered ? .soft : .plain, radius: 10))
        .onHover { hovered = $0 }
    }
}

private struct RecentRow: View {
    let file: URL
    @State private var duration: Double?

    var body: some View {
        HStack(spacing: 12) {
            Thumbnail(file: file).frame(width: 44, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(file.deletingPathExtension().lastPathComponent)
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(Color.ink)
                    .lineLimit(1).truncationMode(.middle)
                Text([file.pathExtension.uppercased(), duration.flatMap { $0 > 0 ? formatTime($0) : nil }].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11)).foregroundStyle(Color.muted)
            }
            Spacer(minLength: 8)
            Text(fileSize(file)).font(.system(size: 11, design: .monospaced)).foregroundStyle(Color.muted)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .task(id: file) { duration = await mediaDuration(file) }
    }
}
