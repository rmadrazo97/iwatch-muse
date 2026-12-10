import SwiftUI
import AVFoundation

/// Settings: one short list, one screen per section, so each fits a 38 mm watch.
///
/// watchOS8: `List`, `Form`, `Toggle`, `Picker`, `TextField`/`SecureField`,
/// `Button(role:)` and `alert(_:isPresented:actions:message:)` are all watchOS 8
/// APIs. No `Stepper` (watchOS 9+).
struct SettingsView: View {
    @EnvironmentObject private var router: Router

    var body: some View {
        List {
            row(.pet, "Pet", "pawprint")
            row(.voice, "Voice", "speaker.wave.2")
            row(.replies, "Replies", "text.bubble")
            row(.feel, "Feel", "hand.tap")
            row(.prompts, "Quick prompts", "bolt")
            row(.connection, "Connection", "wifi")
            row(.reset, "Reset", "arrow.counterclockwise")
            Text("Pip \(PipSettings.appVersion)")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
        // The pushes live outside the list: a watchOS `List` only builds the rows on
        // screen, so a link on a lower row couldn't be opened from code (the error
        // screen's "Settings › Connection" hint).
        .background(sectionLinks)
        .navigationTitle("Settings")
    }

    private func row(_ page: Router.SettingsPage, _ title: String, _ icon: String) -> some View {
        Button {
            router.settingsPage = page
        } label: {
            Label(title, systemImage: icon)
        }
    }

    private var sectionLinks: some View {
        VStack {
            hiddenLink(.pet) { MyPetView() }
            hiddenLink(.voice) { VoiceSettingsView() }
            hiddenLink(.replies) { ReplySettingsView() }
            hiddenLink(.feel) { FeelSettingsView() }
            hiddenLink(.prompts) { PromptSettingsView() }
            hiddenLink(.connection) { ConnectionSettingsView() }
            hiddenLink(.reset) { ResetSettingsView() }
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func hiddenLink<Destination: View>(_ page: Router.SettingsPage,
                                               @ViewBuilder destination: () -> Destination) -> some View {
        NavigationLink(destination: destination(), tag: page, selection: $router.settingsPage) { EmptyView() }
    }
}

// MARK: Voice

struct VoiceSettingsView: View {
    @EnvironmentObject private var settings: PipSettings
    @EnvironmentObject private var assistant: AssistantModel

    private let voices = PipSettings.availableVoices()
    /// Natural voices offered by the relay (loaded when this screen opens).
    @State private var relayVoices: [RelayVoice] = []
    @State private var relayVoiceStatus = "Loading voices…"

    var body: some View {
        Form {
            Section(footer: Text("Off: replies are shown as text only.")) {
                Toggle("Speak replies", isOn: $settings.speaksReplies)
            }
            Section {
                Picker("Voice", selection: $settings.relayVoice) {
                    Text("Pet's own voice").tag("")
                    ForEach(relayVoices) { voice in
                        Text(voice.name).tag(voice.id)
                    }
                    Text("Watch voice").tag(PipSettings.deviceVoice)
                }
                if relayVoices.isEmpty {
                    Text(relayVoiceStatus).font(.footnote).foregroundColor(.secondary)
                }
                Picker("Speed", selection: $settings.speechSpeed) {
                    ForEach(PipSettings.SpeechSpeed.allCases) { speed in
                        Text(speed.label).tag(speed)
                    }
                }
                Button {
                    assistant.previewVoice()
                } label: {
                    Label("Play test phrase", systemImage: "play.fill")
                }
            }
            Section(header: Text("Watch voice"),
                    footer: Text("Used when the relay sends no voice, or with \"Watch voice\" above.")) {
                Picker("Watch voice", selection: $settings.voiceIdentifier) {
                    Text("Default").tag("")
                    ForEach(voices, id: \.identifier) { voice in
                        Text(voice.name).tag(voice.identifier)
                    }
                }
            }
        }
        .navigationTitle("Voice")
        .task { await loadRelayVoices() }
    }

    private func loadRelayVoices() async {
        let client = settings.relayClient()
        do {
            let result = try await client.voices()
            relayVoices = result.voices
            relayVoiceStatus = result.voices.isEmpty ? "The relay has no voices; Pip uses the watch voice." : ""
        } catch {
            relayVoiceStatus = "Couldn't load the relay's voices."
        }
    }
}

// MARK: Replies

struct ReplySettingsView: View {
    @EnvironmentObject private var settings: PipSettings

    var body: some View {
        Form {
            Section(footer: Text("Short asks your pet for one quick sentence.")) {
                Picker("Length", selection: $settings.replyLength) {
                    ForEach(PipSettings.ReplyLength.allCases) { length in
                        Text(length.label).tag(length)
                    }
                }
            }
            Section(header: Text("Text size")) {
                Picker("Text size", selection: $settings.textSize) {
                    ForEach(PipSettings.TextSize.allCases) { size in
                        Text(size.label).tag(size)
                    }
                }
                Text("Hi! Nice to see you.")
                    .font(ReplyText.font(for: settings.textSize, length: 20))
            }
        }
        .navigationTitle("Replies")
    }
}

/// Reply text on the home screen, sized by Settings → Replies → Text size.
enum ReplyText {
    static func font(for size: PipSettings.TextSize, length: Int) -> Font {
        switch size {
        case .small: return .footnote
        // Long replies get a smaller font; anything longer still scrolls with the Digital Crown.
        case .medium: return length > 70 ? .footnote : .body
        case .large: return length > 70 ? .body : .title3
        }
    }
}

// MARK: Feel

struct FeelSettingsView: View {
    @EnvironmentObject private var settings: PipSettings

    var body: some View {
        Form {
            Section(footer: Text("Taps on your wrist when your pet listens, answers or reacts.")) {
                Toggle("Haptics", isOn: $settings.haptics)
            }
            Section(footer: Text("Your pet says hi when you raise your wrist after a nap, and gets dizzy when you shake it.")) {
                Toggle("Wrist raise", isOn: $settings.wristReactions)
                Toggle("Shake", isOn: $settings.shakeReactions)
            }
        }
        .navigationTitle("Feel")
    }
}

// MARK: Quick prompts

struct PromptSettingsView: View {
    @EnvironmentObject private var settings: PipSettings

    var body: some View {
        Form {
            Section(footer: Text("One-tap questions on the Talk screen. Leave one empty to hide it.")) {
                ForEach(settings.quickPrompts.indices, id: \.self) { index in
                    TextField("Prompt \(index + 1)", text: Binding(
                        get: { settings.quickPrompts.indices.contains(index) ? settings.quickPrompts[index] : "" },
                        set: { value in
                            guard settings.quickPrompts.indices.contains(index) else { return }
                            settings.quickPrompts[index] = String(value.prefix(120))
                        }))
                }
            }
            Section {
                if settings.quickPrompts.count < 5 {
                    Button {
                        settings.quickPrompts.append("")
                    } label: {
                        Label("Add prompt", systemImage: "plus")
                    }
                }
                Button("Restore defaults") { settings.quickPrompts = PipSettings.defaultQuickPrompts }
            }
        }
        .navigationTitle("Prompts")
    }
}

// MARK: Connection

struct ConnectionSettingsView: View {
    @EnvironmentObject private var settings: PipSettings
    @State private var newSecret = ""
    @State private var testResult: TestResult?
    @State private var testing = false

    enum TestResult {
        case reachable(ms: Int)
        case failed(String)
    }

    var body: some View {
        Form {
            Section {
                Button {
                    Task { await test() }
                } label: {
                    Label(testing ? "Testing…" : "Test connection", systemImage: "antenna.radiowaves.left.and.right")
                }
                .disabled(testing)
                if let result = testResult {
                    resultView(result)
                }
            }
            Section(header: Text("Relay URL"),
                    footer: Text("Example: http://192.168.1.20:8787 (dev) or https://pip.example.com")) {
                TextField("Relay URL", text: $settings.relayURL)
            }
            Section(header: Text("Shared secret"),
                    footer: Text("Sent as X-Pip-Secret. It is never shown here.")) {
                HStack {
                    Text("Secret")
                    Spacer()
                    Text(settings.hasSecret ? "Set" : "Not set").foregroundColor(.secondary)
                }
                // Saved as soon as the input sheet closes with something in it; the field
                // then empties again, so the secret is never on screen.
                SecureField(settings.hasSecret ? "Replace secret" : "Enter secret", text: $newSecret)
                    .onChange(of: newSecret) { value in
                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        settings.relaySecret = trimmed
                        newSecret = ""
                        Haptics.play(.success)
                    }
                if settings.hasSecret {
                    Button("Remove secret", role: .destructive) { settings.relaySecret = "" }
                }
            }
            Section {
                HStack {
                    Text("App version")
                    Spacer()
                    Text(PipSettings.appVersion).foregroundColor(.secondary)
                }
                .font(.footnote)
            }
        }
        .navigationTitle("Connection")
        #if DEBUG
        // `-demoTestConnection YES` runs the test when the screen opens (screenshots).
        .task {
            if UserDefaults.standard.bool(forKey: "demoTestConnection"), testResult == nil { await test() }
        }
        #endif
    }

    @ViewBuilder
    private func resultView(_ result: TestResult) -> some View {
        switch result {
        case let .reachable(ms):
            Label("Reachable · \(ms) ms", systemImage: "checkmark.circle.fill")
                .foregroundColor(.green)
                .font(.footnote)
        case let .failed(message):
            Label(message, systemImage: "xmark.octagon.fill")
                .foregroundColor(.orange)
                .font(.footnote)
        }
    }

    private func test() async {
        testing = true
        defer { testing = false }
        do {
            let ms = try await settings.relayClient().testConnection()
            testResult = .reachable(ms: ms)
            Haptics.play(.success)
        } catch let error as URLError {
            testResult = .failed(error.code == .timedOut ? "Timed out. Is the relay running?" : "Can't reach the relay.")
            Haptics.play(.failure)
        } catch {
            testResult = .failed(error.localizedDescription)
            Haptics.play(.failure)
        }
    }
}

// MARK: Reset

struct ResetSettingsView: View {
    @EnvironmentObject private var settings: PipSettings
    @EnvironmentObject private var assistant: AssistantModel
    @EnvironmentObject private var router: Router
    @State private var confirm: Action?

    enum Action: String, Identifiable {
        case history, preferences, pet
        var id: String { rawValue }
    }

    var body: some View {
        Form {
            Section(footer: Text("Clears the saved chats and what your pet remembers of the conversation.")) {
                Button("Clear history", role: .destructive) { confirm = .history }
            }
            Section(footer: Text("Voice, replies, feel and quick prompts go back to their defaults. Your pet and connection stay.")) {
                Button("Reset preferences", role: .destructive) { confirm = .preferences }
            }
            Section(footer: Text("Back to the pet picker. Your chats stay.")) {
                Button("Choose a new pet", role: .destructive) { confirm = .pet }
            }
        }
        .navigationTitle("Reset")
        .alert(title, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
               presenting: confirm) { action in
            Button("Confirm", role: .destructive) { perform(action) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var title: String {
        switch confirm {
        case .history: return "Clear history?"
        case .preferences: return "Reset preferences?"
        case .pet: return "Choose a new pet?"
        case nil: return ""
        }
    }

    private func perform(_ action: Action) {
        switch action {
        case .history:
            assistant.clearConversation()
        case .preferences:
            settings.resetPreferences()
        case .pet:
            router.goHome()
            settings.petID = nil
        }
        Haptics.play(.success)
    }
}
