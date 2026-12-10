import SwiftUI
import WatchKit

/// What the character is doing right now. Each state has its own look and motion.
enum CharacterState: String, CaseIterable {
    case idle, listening, thinking, speaking, error
}

/// Word timing for the mouth animation. Kept apart from `AssistantModel` so that
/// word ticks redraw only the character, not the whole screen.
final class MouthClock: ObservableObject {
    @Published var lastWordAt: Date = .distantPast
}

/// Drives the tap → listen → think → speak loop.
@MainActor
final class AssistantModel: ObservableObject {
    @Published private(set) var state: CharacterState = .idle
    @Published private(set) var reply: String = ""
    @Published private(set) var heard: String = ""
    @Published private(set) var errorMessage: String = ""
    /// Time of the last word boundary reported by the speech synthesizer.
    let mouth = MouthClock()
    @Published private(set) var isCharging = false
    /// True when the system dictation sheet could not be presented directly,
    /// so the view should rely on its `TextField` input instead.
    @Published var needsTextFieldInput = false

    /// When set (launch argument `-pinState <state>`), the character is frozen in
    /// that state. Used for screenshots and design review.
    let pinnedState: CharacterState?

    private let settings: MuseSettings
    private let speaker = Speaker()
    private let recorder = Recorder()
    private var history: [Turn] = []
    private var errorResetTask: Task<Void, Never>?
    private var speakingTimeout: Task<Void, Never>?
    private let maxHistoryTurns = 8
    /// Matches the relay's limit on `text` (and on each history turn).
    private let maxTextChars = 1000
    /// Debug: behave as if no interface controller can present dictation.
    private var forceTextFieldFallback = false

    init(settings: MuseSettings) {
        self.settings = settings
        let args = UserDefaults.standard
        pinnedState = args.string(forKey: "pinState").flatMap(CharacterState.init(rawValue:))
        if let pinned = pinnedState {
            state = pinned
            reply = args.string(forKey: "demoReply") ?? ""
            heard = args.string(forKey: "demoHeard") ?? ""
            if pinned == .error { errorMessage = "Can't reach the relay." }
        }

        #if DEBUG
        // Development hook: `-autoAsk "hello"` sends one question at launch, so the
        // full relay round trip can be exercised in the simulator without typing.
        if pinnedState == nil, let question = args.string(forKey: "autoAsk"), !question.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.submit(question) }
        }
        forceTextFieldFallback = args.bool(forKey: "forceTextFieldFallback")
        // `-autoListen YES` acts like a tap on the character at launch (microphone);
        // `-autoDictate YES` acts like a long press (system dictation sheet).
        if pinnedState == nil, args.bool(forKey: "autoListen") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.tapCharacter() }
        }
        if pinnedState == nil, args.bool(forKey: "autoDictate") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.startDictation() }
        }
        #endif

        speaker.onWord = { [weak self] in self?.mouth.lastWordAt = Date() }
        speaker.onFinish = { [weak self] in
            guard let self = self, self.pinnedState == nil, self.state == .speaking else { return }
            self.state = .idle
        }
    }

    // MARK: Input

    /// Tap on the character: start talking, or stop and send if already listening.
    func tapCharacter() {
        guard pinnedState == nil, state != .thinking else { return }
        if recorder.isRecording {
            recorder.stop()
        } else {
            startRecording()
        }
    }

    /// Push-to-talk through the microphone. The relay turns the recording into
    /// text (watchOS has no on-device speech recognizer API).
    private func startRecording() {
        speaker.stop()
        speakingTimeout?.cancel()
        errorResetTask?.cancel()
        needsTextFieldInput = false
        Recorder.requestPermission { [weak self] granted in
            museLog.info("microphone permission: \(granted)")
            guard let self = self, self.state != .thinking else { return }
            guard granted else {
                // No microphone access: fall back to the system dictation sheet.
                self.startDictation()
                return
            }
            do {
                try self.recorder.start { [weak self] outcome in self?.finishRecording(outcome) }
                self.state = .listening
                WKInterfaceDevice.current().play(.start)
                let client = RelayClient(baseURL: self.settings.relayURL, secret: self.settings.relaySecret)
                Task { await client.warmUp() }
            } catch {
                museLog.error("recording failed to start: \(error.localizedDescription, privacy: .public)")
                self.showError(error)
            }
        }
    }

    private func finishRecording(_ outcome: Recorder.Outcome) {
        switch outcome {
        case let .finished(url):
            submitAudio(url)
        case .noSpeech:
            showMessage("I didn't hear anything. Tap and talk.")
        case let .failed(message):
            showMessage(message)
        }
    }

    /// The app is leaving the screen: drop a recording in progress.
    func sceneBecameInactive() {
        guard recorder.isRecording else { return }
        recorder.cancel()
        if state == .listening { state = .idle }
    }

    /// Long press on the character (or no microphone access): system dictation.
    ///
    /// watchOS8: `SFSpeechRecognizer` does not exist on watchOS, so this uses the
    /// system text input sheet (dictation / scribble / emoji) through
    /// `WKExtension.visibleInterfaceController.presentTextInputController`, which
    /// works on watchOS 8. If no interface controller is visible (it can be nil
    /// under the SwiftUI lifecycle), the view's `TextField` is the fallback; on
    /// watchOS a `TextField` tap opens the same system input sheet.
    func startDictation() {
        guard pinnedState == nil else { return }
        guard state != .thinking else { return }
        recorder.cancel()
        speaker.stop()

        guard !forceTextFieldFallback, let controller = WKExtension.shared().visibleInterfaceController else {
            // No interface controller to present from: point at the text field,
            // which opens the same system input sheet.
            needsTextFieldInput = true
            WKInterfaceDevice.current().play(.directionDown)
            return
        }

        needsTextFieldInput = false
        state = .listening
        WKInterfaceDevice.current().play(.start)
        controller.presentTextInputController(withSuggestions: nil, allowedInputMode: .plain) { [weak self] results in
            let text = (results?.first as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            DispatchQueue.main.async {
                guard let self = self else { return }
                if text.isEmpty {
                    if self.state == .listening { self.state = .idle }
                } else {
                    self.submit(text)
                }
            }
        }
    }

    func cancelListening() {
        recorder.cancel()
        if state == .listening { state = .idle }
    }

    // MARK: Ask

    func submit(_ rawText: String) {
        // One question at a time: ignore new input while a reply is on its way.
        guard state != .thinking else { return }
        let text = String(rawText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxTextChars))
        guard pinnedState == nil, !text.isEmpty else {
            cancelListening()
            return
        }
        heard = text
        needsTextFieldInput = false
        speaker.stop()
        speakingTimeout?.cancel()
        errorResetTask?.cancel()
        state = .thinking
        WKInterfaceDevice.current().play(.click)

        let client = RelayClient(baseURL: settings.relayURL, secret: settings.relaySecret)
        let context = history
        Task {
            do {
                let answer = try await client.ask(text, history: context, voice: self.settings.relayVoice)
                self.deliver(question: text, answer: answer)
            } catch {
                self.showError(error)
            }
        }
    }

    /// Sends a microphone recording; the relay answers with what it heard and the reply.
    private func submitAudio(_ fileURL: URL) {
        guard pinnedState == nil, state != .thinking else { return }
        speaker.stop()
        speakingTimeout?.cancel()
        errorResetTask?.cancel()
        state = .thinking
        WKInterfaceDevice.current().play(.click)

        let client = RelayClient(baseURL: settings.relayURL, secret: settings.relaySecret)
        let context = history
        Task {
            defer {
                #if DEBUG
                // Debug builds keep the last question for diagnosis (overwritten each time).
                let keep = fileURL.deletingLastPathComponent().appendingPathComponent("last-question.m4a")
                try? FileManager.default.removeItem(at: keep)
                try? FileManager.default.copyItem(at: fileURL, to: keep)
                #endif
                try? FileManager.default.removeItem(at: fileURL)
            }
            do {
                let result = try await client.askAudio(fileURL: fileURL, history: context, voice: self.settings.relayVoice)
                let question = String(result.transcript.prefix(self.maxTextChars))
                self.heard = question
                self.deliver(question: question, answer: result.answer)
            } catch {
                self.showError(error)
            }
        }
    }

    private func deliver(question: String, answer: Answer) {
        if !question.isEmpty { remember(user: question, assistant: answer.reply) }
        reply = answer.reply
        state = .speaking
        mouth.lastWordAt = Date()
        WKInterfaceDevice.current().play(.success)
        // The relay's natural voice when it sent one; the watch's own voice otherwise
        // (or if the clip won't play).
        if let audio = answer.audio,
           let duration = speaker.play(audio, fallbackText: answer.reply, voiceIdentifier: settings.voiceIdentifier) {
            museLog.info("playing relay voice: \(audio.count) bytes, \(duration, format: .fixed(precision: 1))s")
            scheduleSpeakingTimeout(seconds: duration + 3)
        } else {
            museLog.info("speaking on-device (relay audio: \(answer.audio?.count ?? 0) bytes)")
            if answer.audio == nil { speaker.speak(answer.reply, voiceIdentifier: settings.voiceIdentifier) }
            scheduleSpeakingTimeout(for: answer.reply)
        }
    }

    func clearConversation() {
        history.removeAll()
        reply = ""
        heard = ""
    }

    /// Settings "Test voice": the relay voice if one is picked, else the watch's own.
    func previewVoice() {
        let line = "Hi, I'm \(settings.displayName). Nice to meet you!"
        guard settings.relayVoice != MuseSettings.deviceVoice else {
            speaker.speak(line, voiceIdentifier: settings.voiceIdentifier)
            return
        }
        let client = RelayClient(baseURL: settings.relayURL, secret: settings.relaySecret)
        let voice = settings.relayVoice
        Task {
            if let audio = try? await client.speak(line, voice: voice) {
                self.speaker.play(audio, fallbackText: line, voiceIdentifier: self.settings.voiceIdentifier)
            } else {
                self.speaker.speak(line, voiceIdentifier: self.settings.voiceIdentifier)
            }
        }
    }

    /// Safety net: if the synthesizer never reports that it finished (no audio
    /// route, muted, simulator quirks), return to idle after a generous estimate.
    private func scheduleSpeakingTimeout(for text: String) {
        // ~12 characters per second of speech, plus slack; works for languages without spaces.
        scheduleSpeakingTimeout(seconds: Double(min(60, 4 + text.count / 12)))
    }

    private func scheduleSpeakingTimeout(seconds: TimeInterval) {
        speakingTimeout?.cancel()
        let nanoseconds = UInt64(min(60, max(1, seconds)) * 1_000_000_000)
        speakingTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled, let self = self, self.pinnedState == nil, self.state == .speaking else { return }
            self.speaker.stop()
            self.state = .idle
        }
    }

    private func remember(user: String, assistant: String) {
        history.append(Turn(role: .user, content: String(user.prefix(maxTextChars))))
        history.append(Turn(role: .assistant, content: String(assistant.prefix(maxTextChars))))
        if history.count > maxHistoryTurns * 2 {
            history.removeFirst(history.count - maxHistoryTurns * 2)
        }
    }

    private func showError(_ error: Error) {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .timedOut:
                errorMessage = "Can't reach the relay."
            case .networkConnectionLost, .cancelled:
                // Typically the wrist went down and watchOS suspended the app mid-request.
                errorMessage = "Lost connection. Try again."
            case .appTransportSecurityRequiresSecureConnection:
                errorMessage = "Relay must use HTTPS in this build."
            default:
                errorMessage = urlError.localizedDescription
            }
        } else {
            errorMessage = error.localizedDescription
        }
        enterErrorState()
    }

    /// Shows a short message with the error look, then returns to idle.
    private func showMessage(_ message: String) {
        errorMessage = message
        enterErrorState()
    }

    private func enterErrorState() {
        errorResetTask?.cancel()
        state = .error
        WKInterfaceDevice.current().play(.failure)
        errorResetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, let self = self, self.state == .error else { return }
            self.state = .idle
        }
    }

    // MARK: Charging reaction

    func startBatteryMonitoring() {
        WKInterfaceDevice.current().isBatteryMonitoringEnabled = true
        refreshBattery()
    }

    func refreshBattery() {
        let batteryState = WKInterfaceDevice.current().batteryState
        let charging = batteryState == .charging || batteryState == .full
        if charging && !isCharging && pinnedState == nil {
            WKInterfaceDevice.current().play(.notification)
        }
        isCharging = charging
    }
}
