import SwiftUI
import AVFoundation

struct SettingsView: View {
    @EnvironmentObject private var settings: MuseSettings
    @EnvironmentObject private var assistant: AssistantModel

    private let voices = MuseSettings.availableVoices()
    /// Natural voices offered by the relay (loaded when Settings opens).
    @State private var relayVoices: [RelayVoice] = []
    @State private var relayVoiceStatus = "Loading voices…"

    var body: some View {
        // watchOS8: Form + Picker + TextField/SecureField are all watchOS 7/8 APIs.
        Form {
            Section(header: Text("Character")) {
                TextField("Name", text: $settings.characterName)
                Picker("Look", selection: $settings.look) {
                    ForEach(Look.allCases) { look in
                        Text(look.title).tag(look)
                    }
                }
                Picker("Voice", selection: $settings.relayVoice) {
                    Text("Relay default").tag("")
                    ForEach(relayVoices) { voice in
                        Text(voice.name).tag(voice.id)
                    }
                    Text("Watch voice").tag(MuseSettings.deviceVoice)
                }
                if relayVoices.isEmpty {
                    Text(relayVoiceStatus).font(.footnote).foregroundColor(.secondary)
                }
                Button("Test voice") { assistant.previewVoice() }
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

            Section(header: Text("Relay"),
                    footer: Text("Example: http://192.168.1.20:8787 (dev) or https://muse.example.com")) {
                TextField("Relay URL", text: $settings.relayURL)
                SecureField("Shared secret (optional)", text: $settings.relaySecret)
            }

            Section {
                Button("Forget conversation") { assistant.clearConversation() }
            }
        }
        .navigationTitle("Settings")
        .task { await loadRelayVoices() }
    }

    private func loadRelayVoices() async {
        let client = RelayClient(baseURL: settings.relayURL, secret: settings.relaySecret)
        do {
            let result = try await client.voices()
            relayVoices = result.voices
            relayVoiceStatus = result.voices.isEmpty ? "The relay has no voices; Pip uses the watch voice." : ""
        } catch {
            relayVoiceStatus = "Couldn't load the relay's voices."
        }
    }
}
