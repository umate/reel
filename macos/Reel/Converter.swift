import Foundation

enum Format: String, CaseIterable {
    case mp4, gif, webm
}

/// Everything the editor's Export panel controls. Quick Actions use the two presets below.
struct ExportOptions: Equatable {
    var format: Format
    var maxWidth: Int?               // never upscales; nil keeps the source width
    var fps: Int?                    // nil keeps the source frame rate
    var quality = 0.7                // 0...1
    var trim: ClosedRange<Double>?   // seconds
    var loop = true                  // GIF only
    var speed = 1.0                  // playback speed; 2 = twice as fast

    static let speeds = [0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4] // the editor's Speed stops

    static let quickGIF = ExportOptions(format: .gif, maxWidth: 720, fps: 15)
    static let quickMP4 = ExportOptions(format: .mp4, maxWidth: 1920)

    var ffmpegArgs: [String] {
        var filters: [String] = []
        if speed != 1 { filters.append("setpts=PTS/\(speed)") } // before fps, so frames are picked from the sped-up clip
        if let fps { filters.append("fps=\(fps)") }
        // Even dimensions keep yuv420p encoders happy; GIF doesn't care but it's harmless.
        let width = maxWidth.map { "trunc(min(\($0),iw)/2)*2" } ?? "trunc(iw/2)*2"
        filters.append("scale='\(width)':-2:flags=lanczos")
        let q = min(max(quality, 0), 1)
        let audio = speed == 1 ? [] : ["-af", "atempo=\(speed)"] // keeps pitch; no-op when there's no audio

        switch format {
        case .mp4:
            return ["-vf", filters.joined(separator: ","),
                    "-c:v", "libx264", "-crf", "\(Int((35 - q * 17).rounded()))", "-preset", "medium",
                    "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "128k", "-movflags", "+faststart"] + audio
        case .webm:
            return ["-vf", filters.joined(separator: ","),
                    "-c:v", "libvpx-vp9", "-crf", "\(Int((45 - q * 20).rounded()))", "-b:v", "0",
                    "-row-mt", "1", "-c:a", "libopus", "-b:a", "96k"] + audio
        case .gif:
            // One palette for the whole clip; fewer colours at lower quality.
            let colors = Int(32 + q * 224)
            return ["-vf", filters.joined(separator: ",")
                        + ",split[a][b];[a]palettegen=max_colors=\(colors)[p];[b][p]paletteuse",
                    "-loop", loop ? "0" : "-1"]
        }
    }
}

struct ReelError: LocalizedError {
    let errorDescription: String?
}

let ffmpegPath = "/opt/homebrew/bin/ffmpeg"

/// Runs ffmpeg. Writes to `output`, never overwriting. Cancelling the task stops ffmpeg.
/// `progress` gets the seconds of output written so far, on a background thread.
func convert(_ input: URL, _ options: ExportOptions, to output: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws {
    guard FileManager.default.isExecutableFile(atPath: ffmpegPath) else {
        throw ReelError(errorDescription: "ffmpeg not found. Run: brew install ffmpeg")
    }
    // ffmpeg's -n exits 0 without writing when the file exists, and the cleanup below must only
    // ever delete a file we created, so refuse up front.
    guard !FileManager.default.fileExists(atPath: output.path) else {
        throw ReelError(errorDescription: "\(output.lastPathComponent) already exists")
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: ffmpegPath)
    let trim = options.trim.map { ["-ss", "\($0.lowerBound)", "-to", "\($0.upperBound)"] } ?? []
    process.arguments = ["-loglevel", "error", "-n"] + (progress == nil ? [] : ["-nostats", "-progress", "pipe:1"])
        + trim + ["-i", input.path] + options.ffmpegArgs + [output.path]
    // -progress prints "out_time_us=…" lines; only attach a pipe when someone reads it, or ffmpeg blocks when it fills.
    let stdout = Pipe()
    if let progress {
        process.standardOutput = stdout
        stdout.fileHandleForReading.readabilityHandler = { handle in
            for line in String(decoding: handle.availableData, as: UTF8.self).split(separator: "\n") where line.hasPrefix("out_time_us=") {
                if let us = Double(line.dropFirst("out_time_us=".count)) { progress(max(us, 0) / 1_000_000) }
            }
        }
    }
    defer { stdout.fileHandleForReading.readabilityHandler = nil }
    // stderr goes to a file: a pipe nobody drains blocks ffmpeg once it fills (~64 KB of errors).
    let log = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".log")
    FileManager.default.createFile(atPath: log.path, contents: nil)
    defer { try? FileManager.default.removeItem(at: log) }
    process.standardError = try FileHandle(forWritingTo: log)

    do {
        try Task.checkCancellation()
        try await run(process, log: log, output: output)
    } catch {
        // ffmpeg traps SIGTERM and exits 255, so judge cancellation by the task, not the exit code.
        throw Task.isCancelled ? CancellationError() : error
    }
}

private func run(_ process: Process, log: URL, output: URL) async throws {
    try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            process.terminationHandler = { p in
                if p.terminationStatus == 0 { return cont.resume() }
                let message = ((try? String(contentsOf: log, encoding: .utf8)) ?? "").suffix(2000)
                try? FileManager.default.removeItem(at: output) // drop the partial file
                cont.resume(throwing: ReelError(errorDescription: message.isEmpty ? "ffmpeg exited \(p.terminationStatus)" : String(message)))
            }
            do { try process.run() } catch { cont.resume(throwing: error) }
        }
    } onCancel: {
        if process.isRunning { process.terminate() }
    }
}

/// "Recording.gif" next to the input, or "Recording 2.gif" if that name is taken.
func freeURL(next input: URL, format: Format) -> URL {
    freeURL(in: input.deletingLastPathComponent(), base: input.deletingPathExtension().lastPathComponent, ext: format.rawValue)
}

func freeURL(in dir: URL, base: String, ext: String) -> URL {
    var url = dir.appendingPathComponent(base).appendingPathExtension(ext)
    var n = 2
    while FileManager.default.fileExists(atPath: url.path) {
        url = dir.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
        n += 1
    }
    return url
}
