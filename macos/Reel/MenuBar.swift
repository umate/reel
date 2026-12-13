import AppKit
import SwiftUI

/// The "R•" status item and its popover. A borderless panel (not NSPopover) so it matches the
/// design exactly: no arrow, paper background, rounded card.
@MainActor final class MenuBar: NSObject, NSWindowDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var pillText = "" // redraw only when the shown time changes
    private var panel: KeyPanel?

    override init() {
        super.init()
        item.button?.image = NSImage(named: "MenuBarIcon")
        item.button?.target = self
        item.button?.action = #selector(toggle)
        Capture.shared.onRecordingTick = { [weak self] elapsed in self?.showRecording(elapsed) }
    }

    @objc func toggle() {
        if Capture.shared.isRecording {
            Task { await Capture.shared.stop() }
        } else if let panel {
            panel.close()
        } else {
            show()
        }
    }

    /// While recording the icon becomes an accent "R 0:14" pill (Screen-2); clicking it stops.
    private func showRecording(_ elapsed: Double?) {
        guard let elapsed else {
            item.length = NSStatusItem.squareLength
            item.button?.image = NSImage(named: "MenuBarIcon")
            pillText = ""
            return
        }
        guard formatTime(elapsed) != pillText else { return }
        pillText = formatTime(elapsed)
        item.length = NSStatusItem.variableLength
        item.button?.image = pill(pillText)
    }

    private func pill(_ text: String) -> NSImage {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                                                    .foregroundColor: NSColor.white]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let size = NSSize(width: 35 + ceil(textSize.width), height: 20)
        return NSImage(size: size, flipped: false) { rect in
            NSColor(Color.accent).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
            if let icon = NSImage(named: "MenuBarIcon") {
                let white = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { r in
                    icon.draw(in: r)
                    NSColor.white.set()
                    r.fill(using: .sourceAtop)
                    return true
                }
                white.draw(in: NSRect(x: 8, y: 3, width: 14, height: 14))
            }
            (text as NSString).draw(at: NSPoint(x: 27, y: (size.height - textSize.height) / 2), withAttributes: attrs)
            return true
        }
    }

    private func show() {
        let panel = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: PopoverView { [weak panel] in panel?.close() }
            .onGeometryChange(for: CGSize.self, of: \.size) { [weak self] size in self?.place(size) })
        panel.delegate = self
        self.panel = panel
        place(panel.contentView!.fittingSize)
        activateReel()
        panel.makeKeyAndOrderFront(nil)
    }

    // Close when the user clicks anywhere else.
    func windowDidResignKey(_ notification: Notification) { panel?.close() }
    func windowWillClose(_ notification: Notification) { panel = nil }

    /// Centre under the icon, top edge just below the menu bar, kept on screen.
    private func place(_ size: CGSize) {
        guard let panel, let button = item.button, let window = button.window, let screen = window.screen else { return }
        let icon = window.convertToScreen(button.convert(button.bounds, to: nil))
        var x = icon.midX - size.width / 2
        x = min(max(x, screen.visibleFrame.minX + 8), screen.visibleFrame.maxX - size.width - 8)
        panel.setFrame(NSRect(x: x, y: icon.minY - 6 - size.height, width: size.width, height: size.height), display: true)
    }
}

/// Borderless panels can't become key by default; the popover needs key status for ⌘O.
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}
