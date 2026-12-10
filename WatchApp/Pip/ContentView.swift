import SwiftUI
import Combine
import WatchKit

/// Home: the pet, its reply, and buttons for what you can do right now.
/// Tap the pet to poke it, double-tap to talk, hold for the menu.
struct ContentView: View {
    @EnvironmentObject private var settings: PipSettings
    @EnvironmentObject private var assistant: AssistantModel
    @EnvironmentObject private var pets: PetStore
    @EnvironmentObject private var router: Router
    @State private var typed = ""
    @State private var showsSpin = false
    @State private var spinStart = 0
    @State private var greeted = false
    @StateObject private var shake = ShakeDetector()
    @Environment(\.scenePhase) private var scenePhase

    private let batteryTimer = Timer.publish(every: 10, on: .main, in: .common).autoconnect()

    var body: some View {
        // The Digital Crown scrolls this ScrollView, so a long reply can be read
        // with the crown for free.
        ScrollView {
            VStack(spacing: 6) {
                PetStageView(state: assistant.state,
                             palette: (pets.pet(id: settings.petID) ?? Pet.fallback).palette,
                             animations: pets.animations,
                             mouth: assistant.mouth,
                             charging: assistant.isCharging,
                             isSleepy: assistant.isSleepy,
                             pokes: assistant.pokes,
                             onTap: tapPet,
                             onDoubleTap: { assistant.tapCharacter() },
                             onLongPress: {
                                 Haptics.play(.click)
                                 router.openMenu()
                             })
                    .frame(height: characterHeight)

                if assistant.state == .error {
                    Text(statusLine)
                        .font(.footnote)
                        .foregroundColor(statusColor)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // Right under the pet, so Stop and Retry are always on the first screen.
                controls

                if showsReply {
                    Text(assistant.reply)
                        .font(ReplyText.font(for: settings.textSize, length: assistant.reply.count))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if assistant.state != .error {
                    Text(statusLine)
                        .font(.footnote)
                        .foregroundColor(statusColor)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                }

                // watchOS8: tapping a TextField opens the system input sheet
                // (dictation, scribble). It is the fallback when the system sheet
                // can't be presented directly (see `startDictation`).
                if assistant.needsTextFieldInput {
                    TextField("Ask \(settings.displayName)…", text: $typed)
                        .onSubmit {
                            let text = typed
                            typed = ""
                            assistant.submit(text)
                        }
                        .padding(.top, 4)
                }

                // The crown scrolls this screen, so spinning the pet with the
                // crown happens on its own screen.
                if !pets.turntable.isEmpty {
                    NavigationLink(destination: PetSpinView(name: settings.displayName, frames: pets.turntable,
                                                            startFrame: spinStart),
                                   isActive: $showsSpin) {
                        Label("Spin \(settings.displayName)", systemImage: "arrow.triangle.2.circlepath")
                    }
                }

                // watchOS8: NavigationLink(isActive:) inside NavigationView; the ⋯
                // button and a long press on the pet open it too.
                NavigationLink(destination: MenuView(), isActive: $router.showsMenu) {
                    Label("Menu", systemImage: "list.bullet")
                }
            }
        }
        .navigationTitle(settings.displayName)
        .onAppear {
            assistant.startBatteryMonitoring()
            if !greeted {
                greeted = true
                assistant.greet(firstTime: true)
            }
            shake.onShake = { assistant.shaken() }
            updateShake()
        }
        .onDisappear { shake.stop() }
        // Refresh the pet catalog and, if needed, the chosen pet's art pack.
        .task {
            #if DEBUG
            router.runDemoHook()
            #endif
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
        .onReceive(batteryTimer) { _ in
            assistant.refreshBattery()
            assistant.checkIdle()
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                assistant.sceneBecameInactive()
            } else if settings.wristReactions {
                // Wrist raised: a dozing pet wakes up and says hi.
                assistant.greet(firstTime: false)
            }
            updateShake()
        }
        .onChange(of: settings.shakeReactions) { _ in updateShake() }
        .onChange(of: router.showsMenu) { _ in updateShake() }
    }

    // MARK: Buttons

    /// What you can do right now, as small round buttons under the pet.
    @ViewBuilder
    private var controls: some View {
        switch assistant.state {
        case .idle:
            HStack(spacing: 6) {
                RoundButton(icon: "mic.fill", label: "Talk", tint: .green) { assistant.tapCharacter() }
                if !assistant.reply.isEmpty {
                    RoundButton(icon: "arrow.counterclockwise", label: "Repeat") { assistant.repeatLastReply() }
                }
                RoundButton(icon: "ellipsis", label: "Menu") { router.openMenu() }
            }
        case .listening:
            HStack(spacing: 6) {
                RoundButton(icon: "paperplane.fill", label: "Send", tint: .green) { assistant.tapCharacter() }
                RoundButton(icon: "xmark", label: "Cancel", tint: .red) { assistant.cancelListening() }
            }
        case .thinking:
            EmptyView()
        case .speaking:
            HStack(spacing: 6) {
                RoundButton(icon: "stop.fill", label: "Stop", tint: .red) { assistant.stopSpeaking() }
                RoundButton(icon: "arrow.counterclockwise", label: "Repeat") { assistant.repeatLastReply() }
            }
        case .error:
            if assistant.canRetry {
                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        RoundButton(icon: "arrow.clockwise", label: "Retry", tint: .green) { assistant.retry() }
                        RoundButton(icon: "gearshape", label: "Connection settings") {
                            router.open(.settings, settings: .connection)
                        }
                    }
                    Text("Is the relay running? Check Settings › Connection.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                EmptyView()
            }
        }
    }

    private func tapPet() {
        // While listening, a tap sends what was said (as before).
        if assistant.state == .listening {
            assistant.tapCharacter()
        } else {
            assistant.poke()
        }
    }

    private func updateShake() {
        if settings.shakeReactions && scenePhase == .active && !router.showsMenu {
            shake.start()
        } else {
            shake.stop()
        }
    }

    // MARK: Text

    private var showsReply: Bool {
        !assistant.reply.isEmpty && (assistant.state == .speaking || assistant.state == .idle)
    }

    private var characterHeight: CGFloat {
        // Fill most of the first screen (Series 3: 136×170 or 156×195 points),
        // and make room for the reply text when there is one.
        // An error gets a smaller pet so the message, Retry and the Settings hint fit.
        WKInterfaceDevice.current().screenBounds.height * (showsReply || assistant.state == .error ? 0.32 : 0.44)
    }

    private var statusColor: Color {
        if assistant.needsTextFieldInput { return .yellow }
        if assistant.state == .error { return .orange }
        return .secondary
    }

    private var statusLine: String {
        switch assistant.state {
        case .idle:
            if assistant.needsTextFieldInput { return "Tap the field below to talk" }
            if let bubble = assistant.bubble { return bubble }
            if assistant.isSleepy { return "Zzz… tap to wake me" }
            if assistant.isCharging { return "Mmm, charging. Double-tap to talk." }
            return assistant.heard.isEmpty ? "Double-tap me to talk" : "You: \(assistant.heard)"
        case .listening: return "Listening… tap to send"
        case .thinking: return "Thinking…"
        case .speaking: return assistant.heard.isEmpty ? "" : "You: \(assistant.heard)"
        case .error:
            return assistant.errorMessage
        }
    }
}

/// A small round icon button for the home screen, sized for a 38 mm watch.
struct RoundButton: View {
    let icon: String
    let label: String
    var tint: Color = .white
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(tint)
                // Three fit side by side on a 38 mm Series 3 (136 points wide).
                .frame(width: 36, height: 32)
        }
        .buttonStyle(.plain)
        .background(Capsule().fill(Color.white.opacity(0.15)))
        .accessibilityLabel(label)
    }
}
