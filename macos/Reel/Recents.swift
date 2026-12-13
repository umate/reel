import AVFoundation
import ImageIO

/// The popover's "Recent" list: outputs Reel produced, newest first, persisted in UserDefaults.
@MainActor @Observable final class Recents {
    static let shared = Recents()

    private(set) var files: [URL]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        files = (defaults.stringArray(forKey: "recents") ?? []).map { URL(fileURLWithPath: $0) }
    }

    /// The design shows three rows; files deleted since are skipped.
    var visible: [URL] { Array(files.filter { FileManager.default.fileExists(atPath: $0.path) }.prefix(3)) }

    func add(_ file: URL) {
        files.removeAll { $0 == file }
        files.insert(file, at: 0)
        files = Array(files.prefix(20))
        defaults.set(files.map(\.path), forKey: "recents")
    }
}

/// Seconds of video, for "GIF · 0:08". AVFoundation can't read GIFs, so those sum their frame delays.
func mediaDuration(_ url: URL) async -> Double? {
    if url.pathExtension.lowercased() == "gif" {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return (0..<CGImageSourceGetCount(source)).reduce(0) { total, i in
            let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
            let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? gif?[kCGImagePropertyGIFDelayTime] as? Double ?? 0
            return total + delay
        }
    }
    return try? await AVURLAsset(url: url).load(.duration).seconds
}

func formatTime(_ seconds: Double) -> String {
    let s = Int(seconds.rounded())
    return "\(s / 60):" + String(format: "%02d", s % 60)
}
