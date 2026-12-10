import AVFoundation
import os

/// Recorder diagnostics: levels and outcomes only, never audio or words.
/// Read with `log stream --predicate 'subsystem == "io.github.rmadrazo97.iwatchmuse"'`.
let museLog = Logger(subsystem: "io.github.rmadrazo97.iwatchmuse", category: "voice")

/// Shared between `Recorder` and `Speaker` so a late speech callback never
/// deactivates the audio session while the microphone is recording.
enum AudioSessionUse {
    /// Read from AVFoundation delegate queues; written on the main queue.
    static var isRecording = false
}

/// Push-to-talk recording: small AAC files (mono, 16 kHz) with automatic stop
/// after a pause, when no speech starts, or at a hard length cap.
///
/// watchOS8: `AVAudioSession.requestRecordPermission` and `AVAudioRecorder`
/// (with metering) are available on watchOS 4+. `AVAudioApplication` (the
/// newer permission API) is watchOS 10+, and `SFSpeechRecognizer` does not
/// exist on watchOS, so speech-to-text happens on the relay.
@MainActor
final class Recorder: NSObject {
    enum Outcome {
        /// A recording to upload. The caller deletes the file when done.
        case finished(URL)
        /// Nothing that sounded like speech was heard.
        case noSpeech
        case failed(String)
    }

    /// Stop this long after speech goes quiet.
    var silenceToStop: TimeInterval = 1.5
    /// Give up if no speech starts within this time.
    var noSpeechTimeout: TimeInterval = 6
    /// Hard cap on one question.
    var maxDuration: TimeInterval = 20

    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private var completion: ((Outcome) -> Void)?
    private var startedAt = Date()
    private var noiseFloor: Float = 0
    private var heardSpeech = false
    private var loudTicks = 0
    private var lastLoudAt = Date()
    private var peakLevel: Float = -160
    /// Something clearly above the room noise was heard, even if not loud enough to count as speech.
    private var maybeSpeech = false

    var isRecording: Bool { recorder != nil }

    static func requestPermission(_ done: @escaping (Bool) -> Void) {
        AVAudioSession.sharedInstance().requestRecordPermission { granted in
            DispatchQueue.main.async { done(granted) }
        }
    }

    /// Starts recording. `completion` is called once, on the main queue.
    func start(completion: @escaping (Outcome) -> Void) throws {
        cancel()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default, options: [])
        try session.setActive(true)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("question.m4a")
        try? FileManager.default.removeItem(at: url)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]
        let recorder = try AVAudioRecorder(url: url, settings: settings)
        recorder.isMeteringEnabled = true
        AudioSessionUse.isRecording = true
        guard recorder.record(forDuration: maxDuration + 1) else {
            AudioSessionUse.isRecording = false
            deactivate()
            throw RecorderError.couldNotStart
        }
        self.recorder = recorder
        self.completion = completion
        startedAt = Date()
        lastLoudAt = startedAt
        noiseFloor = 0
        peakLevel = -160
        maybeSpeech = false
        heardSpeech = false
        loudTicks = 0
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// The user tapped again: send what we have.
    func stop() {
        finish(userStopped: true)
    }

    /// Throws the recording away without reporting anything.
    func cancel() {
        guard let recorder = recorder else { return }
        completion = nil
        teardown()
        recorder.deleteRecording()
    }

    private func tick() {
        guard let recorder = recorder else { return }
        let elapsed = Date().timeIntervalSince(startedAt)
        recorder.updateMeters()
        let level = recorder.averagePower(forChannel: 0) // dBFS, -160...0
        peakLevel = max(peakLevel, level)

        // Learn the room's noise level in the first moments, then call anything
        // clearly above it speech.
        if elapsed < 0.3 {
            noiseFloor = noiseFloor == 0 ? level : min(noiseFloor, level)
            return
        }
        // +8 dB over the room: a +12 dB margin missed real speech (peak -31 dB)
        // over a noisy -44 dB room. The relay drops clips that turn out silent.
        let threshold = min(max(noiseFloor + 8, -50), -20)
        if level > noiseFloor + 5 { maybeSpeech = true }
        if level > threshold {
            loudTicks += 1
            if loudTicks >= 2 { heardSpeech = true }
            lastLoudAt = Date()
        } else {
            loudTicks = 0
        }

        if elapsed >= maxDuration {
            finish(userStopped: false)
        } else if heardSpeech, Date().timeIntervalSince(lastLoudAt) >= silenceToStop {
            finish(userStopped: false)
        } else if !heardSpeech, elapsed >= noSpeechTimeout {
            finish(userStopped: false)
        }
    }

    private func finish(userStopped: Bool) {
        guard let recorder = recorder else { return }
        let elapsed = Date().timeIntervalSince(startedAt)
        let done = completion
        completion = nil
        let url = recorder.url
        teardown()
        // A deliberate tap sends the clip even if the level check missed the
        // speech (quiet voice, odd microphone); very short taps are dropped. A
        // timeout with something above the room noise is sent too: the relay
        // answers "I didn't catch that" for silence, without asking Claude.
        museLog.info("recording ended: userStopped=\(userStopped) speech=\(self.heardSpeech) elapsed=\(elapsed, format: .fixed(precision: 1))s floor=\(self.noiseFloor, format: .fixed(precision: 1))dB peak=\(self.peakLevel, format: .fixed(precision: 1))dB")
        if heardSpeech || (userStopped && elapsed >= 0.6) || (!userStopped && maybeSpeech) {
            done?(.finished(url))
        } else {
            try? FileManager.default.removeItem(at: url)
            done?(.noSpeech)
        }
    }

    private func teardown() {
        timer?.invalidate()
        timer = nil
        recorder?.stop()
        recorder = nil
        AudioSessionUse.isRecording = false
        deactivate()
    }

    private func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

enum RecorderError: LocalizedError {
    case couldNotStart
    var errorDescription: String? { "Couldn't start the microphone." }
}
