import AppKit

/// Shared by every Quick Action extension. Reads its preset from Info.plist (ReelPreset),
/// then hands each selected file to Reel, which runs ffmpeg outside the sandbox.
final class ActionRequestHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let preset = Bundle.main.object(forInfoDictionaryKey: "ReelPreset") as? String ?? ""
        let providers = (context.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        let group = DispatchGroup()

        for provider in providers {
            // Finder registers the file under its own type (e.g. com.apple.quicktime-movie), not public.file-url.
            guard let type = provider.registeredTypeIdentifiers.first else { continue }
            group.enter()
            provider.loadItem(forTypeIdentifier: type) { item, _ in
                defer { group.leave() }
                let file = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                guard let file else { return }
                var url = URLComponents(string: "reel://convert")!
                url.queryItems = [.init(name: "preset", value: preset), .init(name: "path", value: file.path)]
                NSWorkspace.shared.open(url.url!)
            }
        }
        group.notify(queue: .main) { context.completeRequest(returningItems: nil) }
    }
}
