import AVFoundation

/// Speaks replies with `AVSpeechSynthesizer` and reports progress so the
/// character's mouth can follow the words.
final class Speaker: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    private let synthesizer = AVSpeechSynthesizer()

    /// Called on the main queue each time a new word of the current utterance starts.
    var onWord: (() -> Void)?
    /// Called on the main queue when the current utterance finishes or is cancelled.
    /// Callbacks for older utterances (e.g. one cut short by `speak`) are ignored.
    var onFinish: (() -> Void)?

    /// The utterance we care about. Only touched on the main queue.
    private var current: AVSpeechUtterance?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String, voiceIdentifier: String) {
        synthesizer.stopSpeaking(at: .immediate)
        configureSession()
        let utterance = AVSpeechUtterance(string: text)
        if !voiceIdentifier.isEmpty, let voice = AVSpeechSynthesisVoice(identifier: voiceIdentifier) {
            utterance.voice = voice
        } else {
            utterance.voice = AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
        }
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        current = utterance
        synthesizer.speak(utterance)
    }

    /// Stops speech without reporting `onFinish`; the caller decides the next state.
    func stop() {
        current = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    /// Short spoken prompts through the watch speaker. `.default` route sharing
    /// keeps output on the built-in speaker; `.longFormAudio` would force
    /// Bluetooth headphones on watchOS.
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
