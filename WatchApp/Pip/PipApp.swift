import SwiftUI

// watchOS8: SwiftUI `App` lifecycle (watchOS 7+). We use `WKExtension` elsewhere,
// not `WKApplication`, and no WidgetKit complications (watchOS 9+).
@main
struct PipApp: App {
    @StateObject private var settings: PipSettings
    @StateObject private var assistant: AssistantModel
    @StateObject private var pets = PetStore()
    @StateObject private var history: HistoryStore
    @StateObject private var router = Router()

    init() {
        let settings = PipSettings()
        let history = HistoryStore()
        _settings = StateObject(wrappedValue: settings)
        _history = StateObject(wrappedValue: history)
        _assistant = StateObject(wrappedValue: AssistantModel(settings: settings, history: history))
    }

    var body: some Scene {
        WindowGroup {
            // watchOS8: NavigationView, not NavigationStack (watchOS 9+).
            NavigationView {
                RootView()
            }
            .environmentObject(settings)
            .environmentObject(assistant)
            .environmentObject(pets)
            .environmentObject(history)
            .environmentObject(router)
        }
    }
}

/// First run: pick and name a pet. After that: the assistant.
struct RootView: View {
    @EnvironmentObject private var settings: PipSettings

    var body: some View {
        if settings.petID == nil {
            PetPickerView()
        } else {
            ContentView()
        }
    }
}
