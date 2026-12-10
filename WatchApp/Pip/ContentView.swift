import SwiftUI
import Combine
import WatchKit

struct ContentView: View {
    @EnvironmentObject private var settings: MuseSettings
    @EnvironmentObject private var assistant: AssistantModel
    @EnvironmentObject private var pets: PetStore
    @State private var typed = ""
    @State private var showsSpin = false
    @State private var spinStart = 0
    @Environment(\.scenePhase) private var scenePhase

    private let batteryTimer = Timer.publish(every: 10, on: .main, in: .common).autoconnect()

    var body: some View {
        // The Digital Crown scrolls this ScrollView, so a long reply can be read
        // with the crown for free.
        ScrollView {
            VStack(spacing: 6) {
                LiveCharacterView(state: assistant.state,
                                  palette: (pets.pet(id: settings.petID) ?? Pet.fallback).palette,
                                  animations: pets.animations,
                                  mouth: assistant.mouth,
                                  charging: assistant.isCharging)
                    .frame(height: characterHeight)
                    .contentShape(Rectangle())
                    // Tap: talk through the microphone (tap again to send early).
                    // Long press: the system dictation / scribble sheet.
                    .onTapGesture { assistant.tapCharacter() }
                    .onLongPressGesture(minimumDuration: 0.5) { assistant.startDictation() }

                if showsReply {
                    // Long replies get a smaller font; anything longer still
                    // scrolls with the Digital Crown.
                    Text(assistant.reply)
                        .font(assistant.reply.count > 70 ? .footnote : .body)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text(statusLine)
                    .font(.footnote)
                    .foregroundColor(assistant.needsTextFieldInput ? .yellow : .secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                // watchOS8: tapping a TextField opens the system input sheet
                // (dictation, scribble). It is the fallback when the microphone
                // can't be used and the sheet can't be presented from a long press.
                TextField("Ask \(settings.displayName)…", text: $typed)
                    .onSubmit {
                        let text = typed
                        typed = ""
                        assistant.submit(text)
                    }
                    .padding(.top, 4)

                // The crown scrolls this screen, so spinning the pet with the
                // crown happens on its own screen.
                if !pets.turntable.isEmpty {
                    NavigationLink(destination: PetSpinView(name: settings.displayName, frames: pets.turntable,
                                                            startFrame: spinStart),
                                   isActive: $showsSpin) {
                        Label("Spin \(settings.displayName)", systemImage: "arrow.triangle.2.circlepath")
                    }
                }

                NavigationLink(destination: SettingsView()) {
                    Label("Settings", systemImage: "gearshape")
                }
            }
        }
        .navigationTitle(settings.displayName)
        .onAppear { assistant.startBatteryMonitoring() }
        // Refresh the pet catalog and, if needed, the chosen pet's art pack.
        .task {
            await pets.refresh(client: settings.relayClient(), chosen: settings.petID)
            #if DEBUG
            // Debug-only: `-demoSpin 2` opens the spin screen on that view (simctl can't turn the crown).
            let args = UserDefaults.standard
            if args.object(forKey: "demoSpin") != nil, !pets.turntable.isEmpty {
                spinStart = args.integer(forKey: "demoSpin")
                showsSpin = true
            }
            #endif
        }
        .onReceive(batteryTimer) { _ in assistant.refreshBattery() }
        .onChange(of: scenePhase) { phase in
            if phase != .active { assistant.sceneBecameInactive() }
        }
    }

    private var showsReply: Bool {
        !assistant.reply.isEmpty && (assistant.state == .speaking || assistant.state == .idle)
    }

    private var characterHeight: CGFloat {
        // Fill most of the first screen (Series 3: 136×170 or 156×195 points),
        // and make room for the reply text when there is one.
        WKInterfaceDevice.current().screenBounds.height * (showsReply ? 0.34 : 0.62)
    }

    private var statusLine: String {
        switch assistant.state {
        case .idle:
            if assistant.needsTextFieldInput { return "Tap the field below to talk" }
            if assistant.isCharging { return "Mmm, charging. Tap me to talk." }
            return assistant.heard.isEmpty ? "Tap me to talk · hold to type" : "You: \(assistant.heard)"
        case .listening: return "Listening… tap to send"
        case .thinking: return "Thinking…"
        case .speaking: return assistant.heard.isEmpty ? "" : "You: \(assistant.heard)"
        case .error: return assistant.errorMessage
        }
    }
}
