import SwiftUI
import Combine
import WatchKit

struct ContentView: View {
    @EnvironmentObject private var settings: MuseSettings
    @EnvironmentObject private var assistant: AssistantModel
    @State private var typed = ""

    private let batteryTimer = Timer.publish(every: 10, on: .main, in: .common).autoconnect()

    var body: some View {
        // The Digital Crown scrolls this ScrollView, so a long reply can be read
        // with the crown for free.
        ScrollView {
            VStack(spacing: 6) {
                LiveCharacterView(state: assistant.state,
                                  look: settings.look,
                                  lastWordAt: assistant.lastWordAt,
                                  charging: assistant.isCharging)
                    .frame(height: characterHeight)
                    .contentShape(Rectangle())
                    .onTapGesture { assistant.startListening() }

                Text(statusLine)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                if !assistant.reply.isEmpty && assistant.state != .error {
                    Text(assistant.reply)
                        .font(.body)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }

                // watchOS8: tapping a TextField opens the system input sheet
                // (dictation, scribble). It is the fallback when the dictation
                // sheet can't be presented from the character tap, and also
                // handy in the simulator, where dictation isn't available.
                TextField("Ask \(settings.displayName)…", text: $typed)
                    .onSubmit {
                        let text = typed
                        typed = ""
                        assistant.submit(text)
                    }
                    .padding(.top, 4)

                NavigationLink(destination: SettingsView()) {
                    Label("Settings", systemImage: "gearshape")
                }
            }
        }
        .navigationTitle(settings.displayName)
        .onAppear { assistant.startBatteryMonitoring() }
        .onReceive(batteryTimer) { _ in assistant.refreshBattery() }
    }

    private var characterHeight: CGFloat {
        // Fill most of the first screen (Series 3: 136×170 or 156×195 points).
        WKInterfaceDevice.current().screenBounds.height * 0.62
    }

    private var statusLine: String {
        switch assistant.state {
        case .idle:
            if assistant.isCharging { return "Mmm, charging. Tap me to talk." }
            return assistant.heard.isEmpty ? "Tap me to talk" : "You: \(assistant.heard)"
        case .listening: return "Listening…"
        case .thinking: return "Thinking…"
        case .speaking: return assistant.heard.isEmpty ? "" : "You: \(assistant.heard)"
        case .error: return assistant.errorMessage
        }
    }
}
