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
    /// The error is about reaching the relay, so the screen offers Retry and a
    /// hint to Settings → Connection. It stays until the user acts.
    @Published private(set) var canRetry = false
    /// Nothing happened for a while: the pet dozes off (drawn by the home view).
    @Published private(set) var isSleepy = false
    /// A short line from the pet (a greeting or a reaction to a poke), shown for a few seconds.
    @Published private(set) var bubble: String?
    /// Bumped on every poke, so the view can bounce the pet.
    @Published private(set) var pokes = 0

    /// When set (launch argument `-pinState <state>`), the character is frozen in
    /// that state. Used for screenshots and design review.
    let pinnedState: CharacterState?

    private let settings: PipSettings
    private let historyStore: HistoryStore
    /// The last question that failed to send, for Retry (nil for a recording that never got transcribed).
    private var failedQuestion: String?
    /// The last reply's relay clip, for Repeat (one clip, a few KB).
    private var lastReplyAudio: Data?
    private var lastActivity = Date()
    private var bubbleTask: Task<Void, Never>?
    /// Seconds without any interaction before the pet gets sleepy.
    private let sleepAfter: TimeInterval = 90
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

    init(settings: PipSettings, history: HistoryStore) {
        self.settings = settings
        self.historyStore = history
        let args = UserDefaults.standard
        pinnedState = args.string(forKey: "pinState").flatMap(CharacterState.init(rawValue:))
        if let pinned = pinnedState {
            state = pinned
            reply = args.string(forKey: "demoReply") ?? ""
            heard = args.string(forKey: "demoHeard") ?? ""
            if pinned == .error {
                errorMessage = "Can't reach the relay."
                canRetry = true
            }
            isSleepy = args.bool(forKey: "demoSleepy")
        }

        #if DEBUG
        // Development hook: `-autoAsk "hello"` sends one question at launch, so the
        // full relay round trip can be exercised in the simulator without typing.
        if pinnedState == nil, let question = args.string(forKey: "autoAsk"), !question.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.submit(question) }
        }
        forceTextFieldFallback = args.bool(forKey: "forceTextFieldFallback")
        // `-demoBubble "Hi!"` shows a pet line (screenshots).
        bubble = args.string(forKey: "demoBubble")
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
        noteActivity()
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
        clearError()
        needsTextFieldInput = false
        Recorder.requestPermission { [weak self] granted in
            pipLog.info("microphone permission: \(granted)")
            guard let self = self, self.state != .thinking else { return }
            guard granted else {
                // No microphone access: fall back to the system dictation sheet.
                self.startDictation()
                return
            }
            do {
                try self.recorder.start { [weak self] outcome in self?.finishRecording(outcome) }
                self.state = .listening
                Haptics.play(.start)
                let client = self.settings.relayClient()
                Task { await client.warmUp() }
            } catch {
                pipLog.error("recording failed to start: \(error.localizedDescription, privacy: .public)")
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
        clearError()
        noteActivity()

        guard !forceTextFieldFallback, let controller = WKExtension.shared().visibleInterfaceController else {
            // No interface controller to present from: point at the text field,
            // which opens the same system input sheet.
            needsTextFieldInput = true
            Haptics.play(.directionDown)
            return
        }

        needsTextFieldInput = false
        state = .listening
        Haptics.play(.start)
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
        noteActivity()
        clearError()
        heard = text
        needsTextFieldInput = false
        speaker.stop()
        speakingTimeout?.cancel()
        errorResetTask?.cancel()
        state = .thinking
        Haptics.play(.click)

        let client = settings.relayClient()
        let context = history
        Task {
            do {
                let answer = try await client.ask(text, history: context, voice: self.settings.requestedVoice)
                self.deliver(question: text, answer: answer)
            } catch {
                self.failedQuestion = text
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
        Haptics.play(.click)

        let client = settings.relayClient()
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
                let result = try await client.askAudio(fileURL: fileURL, history: context, voice: self.settings.requestedVoice)
                let question = String(result.transcript.prefix(self.maxTextChars))
                self.heard = question
                self.deliver(question: question, answer: result.answer)
            } catch {
                // The recording is gone; Retry starts listening again.
                self.failedQuestion = nil
                self.showError(error)
            }
        }
    }

    private func deliver(question: String, answer: Answer) {
        if !question.isEmpty {
            remember(user: question, assistant: answer.reply)
            historyStore.add(question: question, reply: answer.reply)
        }
        failedQuestion = nil
        reply = answer.reply
        lastReplyAudio = answer.audio
        noteActivity()
        Haptics.play(.success)
        guard settings.speaksReplies else {
            // Text-only replies: show it, stay quiet.
            state = .idle
            return
        }
        say(answer.reply, audio: answer.audio)
    }

    /// Speaks a reply: the relay's natural voice when there is a clip, the watch's own voice otherwise
    /// (or if the clip won't play).
    private func say(_ text: String, audio: Data?) {
        state = .speaking
        mouth.lastWordAt = Date()
        let rate = settings.speechSpeed.utteranceRate
        if let audio = audio,
           let duration = speaker.play(audio, fallbackText: text, voiceIdentifier: settings.voiceIdentifier, rate: rate) {
            pipLog.info("playing relay voice: \(audio.count) bytes, \(duration, format: .fixed(precision: 1))s")
            scheduleSpeakingTimeout(seconds: duration + 3)
        } else {
            pipLog.info("speaking on-device (relay audio: \(audio?.count ?? 0) bytes)")
            if audio == nil { speaker.speak(text, voiceIdentifier: settings.voiceIdentifier, rate: rate) }
            scheduleSpeakingTimeout(for: text)
        }
    }

    // MARK: Talking controls

    /// Stop button while the pet talks. `Speaker.stop()` reports no finish, so settle the state here.
    func stopSpeaking() {
        speaker.stop()
        speakingTimeout?.cancel()
        noteActivity()
        if pinnedState == nil, state == .speaking { state = .idle }
    }

    /// Repeat button: says the last reply again (same clip, no new request).
    func repeatLastReply() {
        guard pinnedState == nil, !reply.isEmpty, state != .thinking, state != .listening else { return }
        noteActivity()
        say(reply, audio: lastReplyAudio)
    }

    /// History → Play: shows an old reply and speaks it again. The relay voices it
    /// with `/speak`; without the relay (or with the watch voice) the watch speaks it.
    func replay(_ exchange: Exchange) {
        guard pinnedState == nil, state != .thinking, state != .listening else { return }
        noteActivity()
        speaker.stop()
        heard = exchange.question
        reply = exchange.reply
        lastReplyAudio = nil
        guard settings.speaksReplies else {
            state = .idle
            return
        }
        let voice = settings.relayVoice
        guard voice != PipSettings.deviceVoice else {
            say(exchange.reply, audio: nil)
            return
        }
        let client = settings.relayClient()
        state = .thinking
        Task {
            let audio = try? await client.speak(String(exchange.reply.prefix(200)), voice: voice)
            guard self.state == .thinking else { return }
            // /speak caps the text at 200 characters; longer replies use the watch voice.
            let clip = exchange.reply.count <= 200 ? audio : nil
            self.lastReplyAudio = clip
            self.say(exchange.reply, audio: clip)
        }
    }

    /// Retry button after the relay couldn't be reached.
    func retry() {
        guard pinnedState == nil else { return }
        let question = failedQuestion
        clearError()
        if let question = question {
            submit(question)
        } else {
            state = .idle
            tapCharacter()
        }
    }

    /// Dismisses a lingering error without retrying.
    func dismissError() {
        guard pinnedState == nil, state == .error else { return }
        clearError()
        state = .idle
    }

    private func clearError() {
        errorResetTask?.cancel()
        canRetry = false
    }

    /// History → Clear: forgets the saved list and what the pet remembers of the conversation.
    func clearConversation() {
        history.removeAll()
        historyStore.clear()
        reply = ""
        heard = ""
        lastReplyAudio = nil
    }

    // MARK: Pet reactions

    /// Single tap on the pet: a little bounce and a line. Wakes it up.
    func poke() {
        guard pinnedState == nil || pinnedState == .idle else { return }
        let wasSleepy = isSleepy
        noteActivity()
        pokes += 1
        Haptics.play(.click)
        if state == .error { dismissError() }
        guard state == .idle else { return }
        let lines = wasSleepy
            ? ["Huh? I'm awake!", "Mmm… five more minutes.", "Oh! Hi there."]
            : ["Hehe, that tickles!", "Boop!", "Hi! Double-tap to talk.", "I'm here!", "Wheee!"]
        showBubble(lines.randomElement() ?? "Hi!")
    }

    /// Wrist shake (Settings → Feel → Shake).
    func shaken() {
        guard pinnedState == nil, state == .idle else { return }
        noteActivity()
        pokes += 1
        Haptics.play(.retry)
        showBubble(["Whoa, I'm dizzy!", "Wheee, again!", "The room is spinning!"].randomElement() ?? "Whoa!")
    }

    /// The app opened, or the wrist came up (Settings → Feel → Wrist raise).
    func greet(firstTime: Bool) {
        guard pinnedState == nil, state == .idle, bubble == nil else { return }
        // The idle timer doesn't run while the wrist is down, so judge the nap by the clock.
        let wasSleepy = isSleepy || Date().timeIntervalSince(lastActivity) > sleepAfter
        noteActivity()
        if !firstTime && !wasSleepy { return }
        let hour = Calendar.current.component(.hour, from: Date())
        let name = settings.displayName
        let line: String
        if wasSleepy && !firstTime {
            line = "*yawn* Oh, you're back!"
        } else if hour < 12 {
            line = "Good morning! \(name) is ready."
        } else if hour < 18 {
            line = "Hi! \(name) missed you."
        } else {
            line = "Good evening! Want to chat?"
        }
        Haptics.play(.notification)
        showBubble(line)
    }

    /// Called from the screen's 10 s timer: doze off after a while with nothing going on.
    func checkIdle() {
        guard pinnedState == nil, state == .idle, !isSleepy else { return }
        if Date().timeIntervalSince(lastActivity) > sleepAfter { isSleepy = true }
    }

    func noteActivity() {
        lastActivity = Date()
        if isSleepy { isSleepy = false }
    }

    private func showBubble(_ line: String) {
        bubble = line
        bubbleTask?.cancel()
        bubbleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            self?.bubble = nil
        }
    }

    /// Settings "Test voice": the relay voice if one is picked, else the watch's own.
    func previewVoice() {
        let line = "Hi, I'm \(settings.displayName). Nice to meet you!"
        let rate = settings.speechSpeed.utteranceRate
        guard settings.relayVoice != PipSettings.deviceVoice else {
            speaker.speak(line, voiceIdentifier: settings.voiceIdentifier, rate: rate)
            return
        }
        let client = settings.relayClient()
        let voice = settings.relayVoice
        Task {
            if let audio = try? await client.speak(line, voice: voice) {
                self.speaker.play(audio, fallbackText: line, voiceIdentifier: self.settings.voiceIdentifier, rate: rate)
            } else {
                self.speaker.speak(line, voiceIdentifier: self.settings.voiceIdentifier, rate: rate)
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
                canRetry = true
            case .networkConnectionLost, .cancelled:
                // Typically the wrist went down and watchOS suspended the app mid-request.
                errorMessage = "Lost connection. Try again."
                canRetry = true
            case .appTransportSecurityRequiresSecureConnection:
                errorMessage = "Relay must use HTTPS in this build."
            default:
                errorMessage = urlError.localizedDescription
            }
        } else {
            errorMessage = error.localizedDescription
            // A bad URL or a wrong secret: the fix is in Settings → Connection.
            if case RelayError.badURL = error { canRetry = true }
            if case let RelayError.http(code, _) = error, code == 401 || code >= 500 { canRetry = true }
        }
        enterErrorState()
    }

    /// Shows a short message with the error look, then returns to idle.
    private func showMessage(_ message: String) {
        canRetry = false
        errorMessage = message
        enterErrorState()
    }

    private func enterErrorState() {
        errorResetTask?.cancel()
        state = .error
        Haptics.play(.failure)
        // Connection problems stay on screen with Retry; small hiccups clear themselves.
        guard !canRetry else { return }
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
            Haptics.play(.notification)
        }
        isCharging = charging
    }
}
