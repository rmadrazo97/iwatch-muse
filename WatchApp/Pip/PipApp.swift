import SwiftUI

// watchOS8: SwiftUI `App` lifecycle (watchOS 7+). We use `WKExtension` elsewhere,
// not `WKApplication`, and no WidgetKit complications (watchOS 9+).
@main
struct MuseApp: App {
    @StateObject private var settings: MuseSettings
    @StateObject private var assistant: AssistantModel
    @StateObject private var pets = PetStore()

    init() {
        let settings = MuseSettings()
        _settings = StateObject(wrappedValue: settings)
        _assistant = StateObject(wrappedValue: AssistantModel(settings: settings))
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
        }
    }
}

/// First run: pick and name a pet. After that: the assistant.
struct RootView: View {
    @EnvironmentObject private var settings: MuseSettings

    var body: some View {
        if settings.petID == nil {
            PetPickerView()
        } else {
            ContentView()
        }
    }
}
