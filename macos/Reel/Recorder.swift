import AVFoundation
import ScreenCaptureKit

/// Maps capture timestamps (host clock) to file timestamps so pauses leave no gap.
/// Pauses are measured by the clock, not by frames: ScreenCaptureKit only sends frames when pixels change.
struct Timeline {
    private(set) var isPaused = false
    private var offset = CMTime.zero
    private var pausedAt = CMTime.zero
    private var resumedAt = CMTime.negativeInfinity
    static let frame = CMTime(value: 1, timescale: 60)

    mutating func pause(at now: CMTime) {
        guard !isPaused else { return }
        isPaused = true
        pausedAt = now
    }

    mutating func resume(at now: CMTime) {
        guard isPaused else { return }
        offset = offset + (now - pausedAt)
        resumedAt = now
        isPaused = false
    }

    /// nil while paused, and for buffers captured before the last resume but delivered after it.
    func map(_ pts: CMTime) -> CMTime? {
        isPaused || pts < resumedAt ? nil : pts - offset
    }

    /// File time of the moment the recording ends.
    func end(at now: CMTime) -> CMTime { (isPaused ? pausedAt : now) - offset }
}

/// The mic with this `uniqueID`, or the macOS default input when it's nil or unplugged.
func microphone(_ id: String?) -> AVCaptureDevice? {
    id.flatMap(AVCaptureDevice.init(uniqueID:)) ?? AVCaptureDevice.default(for: .audio)
}

/// Records an SCStream (screen) plus the microphone into a .mov with AVAssetWriter.
/// All mutable state lives on `queue`, which is also where both captures deliver their buffers.
final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let url: URL
    private let queue = DispatchQueue(label: "reel.recorder")
    private var stream: SCStream! // created after super.init so it can use self as delegate
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let audio: AVAssetWriterInput?
    // The mic goes through AVCaptureSession rather than ScreenCaptureKit: SCK passed some devices' formats
    // through mislabelled (the Scarlett switching between packed and 4-byte 24-bit gave loud noise), while
    // AVCaptureAudioDataOutput converts whatever the device sends into the format asked for below.
    private let micSession: AVCaptureSession?
    private let micOutput = AVCaptureAudioDataOutput()
    private var timeline = Timeline()
    private var started = false
    private var micMuted = false
    private var lastFrame: CMSampleBuffer? // already retimed

    /// `pixelSize` must match the stream's output size; it's rounded down to even for H.264.
    init(filter: SCContentFilter, sourceRect: CGRect?, pixelSize: CGSize, mic: Bool, micID: String? = nil, url: URL) throws {
        self.url = url
        let width = Int(pixelSize.width) & ~1, height = Int(pixelSize.height) & ~1

        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        if let sourceRect { config.sourceRect = sourceRect }
        config.minimumFrameInterval = Timeline.frame
        config.showsCursor = true
        config.queueDepth = 6

        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        video.expectsMediaDataInRealTime = true
        writer.add(video)
        if mic {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 1,
                AVSampleRateKey: 48_000,
                AVEncoderBitRateKey: 128_000,
            ])
            input.expectsMediaDataInRealTime = true
            writer.add(input)
            audio = input

            guard let device = microphone(micID) else { throw ReelError(errorDescription: "No microphone found") }
            let session = AVCaptureSession()
            let deviceInput = try AVCaptureDeviceInput(device: device)
            micOutput.audioSettings = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false,
                AVLinearPCMIsBigEndianKey: false,
            ]
            guard session.canAddInput(deviceInput), session.canAddOutput(micOutput) else {
                throw ReelError(errorDescription: "Couldn't use \(device.localizedName)")
            }
            session.addInput(deviceInput)
            session.addOutput(micOutput)
            micSession = session
        } else {
            audio = nil
            micSession = nil
        }

        super.init()
        stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        micOutput.setSampleBufferDelegate(self, queue: queue)
    }

    func start() async throws {
        if let micSession { await onBackground { micSession.startRunning() } } // blocks while the device opens
        try await stream.startCapture()
    }

    /// The mic's level in dBFS (about -60 silent … 0 loudest), nil when recording without it.
    var micLevel: Float? { micOutput.connections.first?.audioChannels.map(\.averagePowerLevel).max() }

    func setPaused(_ paused: Bool) {
        let now = CMClockGetTime(CMClockGetHostTimeClock()) // the clock SCK stamps buffers with
        queue.async { paused ? self.timeline.pause(at: now) : self.timeline.resume(at: now) }
    }
    func setMicMuted(_ muted: Bool) { queue.async { self.micMuted = muted } }

    /// Stops capture and finishes the file.
    func stop() async throws -> URL {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        try? await stream.stopCapture()
        if let micSession { await onBackground { micSession.stopRunning() } }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async {
                guard self.started else { return cont.resume() }
                // A still screen sends no frames, so repeat the last one at the moment Stop was pressed;
                // otherwise a 10 s recording of a static screen would come out a few frames long.
                let end = self.timeline.end(at: now)
                if let last = self.lastFrame, end > last.presentationTimeStamp, self.video.isReadyForMoreMediaData,
                   let held = last.retimed(to: end) {
                    self.video.append(held)
                }
                self.writer.endSession(atSourceTime: end)
                self.video.markAsFinished()
                self.audio?.markAsFinished()
                self.writer.finishWriting { cont.resume() }
            }
        }
        guard writer.status == .completed else {
            throw ReelError(errorDescription: writer.error?.localizedDescription ?? "Nothing was recorded")
        }
        return url
    }

    /// The source went away (window closed, display unplugged): keep what was recorded.
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in await Capture.shared.stop() }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        // SCK also sends idle/blank status frames; only complete frames carry pixels.
        guard buffer.isValid, type == .screen,
              let info = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pts = timeline.map(buffer.presentationTimeStamp) else { return }
        if !started {
            guard writer.startWriting() else { return }
            writer.startSession(atSourceTime: pts)
            started = true
        }
        if let last = lastFrame, pts <= last.presentationTimeStamp { return } // keep timestamps increasing
        if video.isReadyForMoreMediaData, let retimed = buffer.retimed(to: pts), video.append(retimed) { lastFrame = retimed }
    }

    /// Mic buffers. Their timestamps are on the capture session's clock; the timeline runs on the host clock, like SCK's.
    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard started, !micMuted, let audio, audio.isReadyForMoreMediaData, buffer.isValid else { return }
        var pts = buffer.presentationTimeStamp
        if let clock = micSession?.synchronizationClock { pts = CMSyncConvertTime(pts, from: clock, to: CMClockGetHostTimeClock()) }
        guard let mapped = timeline.map(pts), let retimed = buffer.retimed(to: mapped) else { return }
        audio.append(retimed)
    }
}

/// Runs blocking capture-session calls off the main thread.
private func onBackground(_ work: @escaping @Sendable () -> Void) async {
    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
        DispatchQueue.global(qos: .userInitiated).async { work(); cont.resume() }
    }
}

private extension CMSampleBuffer {
    /// Moves the buffer to start at `pts`, shifting every timing entry by the same delta (audio buffers carry many samples).
    func retimed(to pts: CMTime) -> CMSampleBuffer? {
        let delta = pts - presentationTimeStamp
        if delta == .zero { return self }
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(self, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        var timings = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        CMSampleBufferGetSampleTimingInfoArray(self, entryCount: count, arrayToFill: &timings, entriesNeededOut: &count)
        for i in timings.indices {
            timings[i].presentationTimeStamp = timings[i].presentationTimeStamp + delta
            timings[i].decodeTimeStamp = .invalid
        }
        var copy: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: self, sampleTimingEntryCount: count,
                                              sampleTimingArray: &timings, sampleBufferOut: &copy)
        return copy
    }
}
