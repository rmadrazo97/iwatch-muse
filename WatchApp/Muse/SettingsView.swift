import SwiftUI
import AVFoundation

struct SettingsView: View {
    @EnvironmentObject private var settings: MuseSettings
    @EnvironmentObject private var assistant: AssistantModel

    private let voices = MuseSettings.availableVoices()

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
                Picker("Voice", selection: $settings.voiceIdentifier) {
                    Text("Default").tag("")
                    ForEach(voices, id: \.identifier) { voice in
                        Text(voice.name).tag(voice.identifier)
                    }
                }
                Button("Test voice") { assistant.previewVoice() }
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
    }
}
