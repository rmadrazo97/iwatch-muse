import AVFoundation

/// Speaks replies and reports progress so the character's mouth can follow.
///
/// Two ways to speak:
/// - `play(_:fallbackText:voiceIdentifier:)`: a natural voice clip made by the relay
///   (AAC in an .m4a), played with `AVAudioPlayer`. The mouth follows the clip's
///   loudness (metering). If the clip can't be played, it falls back to speech.
/// - `speak(_:voiceIdentifier:)`: on-device `AVSpeechSynthesizer`; the mouth
///   follows word boundaries.
///
/// watchOS8: `AVAudioPlayer` (with metering) and `AVSpeechSynthesizer` are
/// watchOS 3+/7+ APIs.
final class Speaker: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate, @unchecked Sendable {
    private let synthesizer = AVSpeechSynthesizer()

    /// Called on the main queue for each word (speech) or syllable-like peak (clip).
    var onWord: (() -> Void)?
    /// Called on the main queue when the current utterance or clip finishes.
    /// Callbacks for older utterances (e.g. one cut short by `speak`) are ignored.
    var onFinish: (() -> Void)?

    /// The utterance we care about. Only touched on the main queue.
    private var current: AVSpeechUtterance?
    /// The clip being played. Only touched on the main queue.
    private var player: AVAudioPlayer?
    private var meterTimer: Timer?
    private var wasLoud = false
    private var lastPeak = Date.distantPast

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    /// Plays a relay voice clip. Returns its duration, or nil if it couldn't be
    /// played and on-device speech was used instead.
    @discardableResult
    func play(_ audio: Data, fallbackText: String, voiceIdentifier: String,
              rate: Float = AVSpeechUtteranceDefaultSpeechRate) -> TimeInterval? {
        stop()
        configureSession()
        do {
            let player = try AVAudioPlayer(data: audio, fileTypeHint: AVFileType.m4a.rawValue)
            player.delegate = self
            player.isMeteringEnabled = true
            guard player.prepareToPlay(), player.play() else { throw SpeakerError.couldNotPlay }
            self.player = player
            startMetering()
            return player.duration
        } catch {
            speak(fallbackText, voiceIdentifier: voiceIdentifier, rate: rate)
            return nil
        }
    }

    /// `rate` follows Settings → Voice → Speed (the relay applies it to its own clips).
    func speak(_ text: String, voiceIdentifier: String, rate: Float = AVSpeechUtteranceDefaultSpeechRate) {
        stop()
        configureSession()
        let utterance = AVSpeechUtterance(string: text)
        if !voiceIdentifier.isEmpty, let voice = AVSpeechSynthesisVoice(identifier: voiceIdentifier) {
            utterance.voice = voice
        } else {
            utterance.voice = AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
        }
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, rate))
        current = utterance
        synthesizer.speak(utterance)
    }

    /// Stops speech and clips without reporting `onFinish`; the caller decides the next state.
    func stop() {
        current = nil
        synthesizer.stopSpeaking(at: .immediate)
        stopClip()
    }

    private func stopClip() {
        meterTimer?.invalidate()
        meterTimer = nil
        if let player = player {
            self.player = nil
            player.delegate = nil
            player.stop()
            deactivateSession()
        }
    }

    /// Opens the mouth on each rise in loudness, and keeps it moving during long
    /// loud stretches, so it roughly follows the syllables.
    private func startMetering() {
        wasLoud = false
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self = self, let player = self.player else { return }
            player.updateMeters()
            let level = player.averagePower(forChannel: 0)
            let loud = level > -30
            let now = Date()
            if loud && (!self.wasLoud || now.timeIntervalSince(self.lastPeak) > 0.22) {
                self.lastPeak = now
                self.onWord?()
            }
            self.wasLoud = loud
        }
        RunLoop.main.add(timer, forMode: .common)
        meterTimer = timer
    }

    /// Short prompts through the watch speaker. `.default` route sharing keeps
    /// output on the built-in speaker; `.longFormAudio` would force Bluetooth
    /// headphones on watchOS.
    private func configureSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .voicePrompt, policy: .default, options: [])
        try? session.setActive(true)
    }

    private func deactivateSession() {
        // A late callback must not pull the session out from under the microphone.
        guard !AudioSessionUse.isRecording else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: AVAudioPlayerDelegate

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async {
            guard player === self.player else { return }
            self.stopClip()
            self.onFinish?()
        }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        DispatchQueue.main.async {
            guard player === self.player else { return }
            self.stopClip()
            self.onFinish?()
        }
    }

    // MARK: AVSpeechSynthesizerDelegate

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance) {
        DispatchQueue.main.async {
            guard utterance === self.current else { return }
            self.onWord?()
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        if !synthesizer.isSpeaking { deactivateSession() }
        DispatchQueue.main.async {
            guard utterance === self.current else { return }
            self.current = nil
            self.onFinish?()
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        // Release the audio session unless a new utterance has already started.
        if !synthesizer.isSpeaking { deactivateSession() }
        DispatchQueue.main.async {
            guard utterance === self.current else { return }
            self.current = nil
            self.onFinish?()
        }
    }
}

enum SpeakerError: Error {
    case couldNotPlay
}
