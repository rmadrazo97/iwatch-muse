import SwiftUI

// watchOS8: SwiftUI `App` lifecycle (watchOS 7+). We use `WKExtension` elsewhere,
// not `WKApplication`, and no WidgetKit complications (watchOS 9+).
@main
struct MuseApp: App {
    @StateObject private var settings: MuseSettings
    @StateObject private var assistant: AssistantModel

    init() {
        let settings = MuseSettings()
        _settings = StateObject(wrappedValue: settings)
        _assistant = StateObject(wrappedValue: AssistantModel(settings: settings))
    }

    var body: some Scene {
        WindowGroup {
            // watchOS8: NavigationView, not NavigationStack (watchOS 9+).
            NavigationView {
                ContentView()
            }
            .environmentObject(settings)
            .environmentObject(assistant)
        }
    }
}
