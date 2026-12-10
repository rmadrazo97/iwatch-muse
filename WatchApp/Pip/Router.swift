import SwiftUI

/// Where the user is in the app beyond the home screen. One object so a
/// long press, a button or a debug launch argument can open any screen, and
/// any screen can send the user back home.
@MainActor
final class Router: ObservableObject {
    enum Page: String { case talk, history, pet, settings }
    enum SettingsPage: String { case pet, voice, replies, feel, prompts, connection, reset }

    /// The menu is pushed on top of the home screen.
    @Published var showsMenu = false
    /// The screen pushed from the menu, if any.
    @Published var page: Page?
    /// The Settings section pushed from Settings, if any.
    @Published var settingsPage: SettingsPage?

    func openMenu() {
        page = nil
        settingsPage = nil
        showsMenu = true
    }

    /// Opens a screen from home (for example Settings → Connection from the error hint).
    func open(_ page: Page, settings: SettingsPage? = nil) {
        settingsPage = nil
        showsMenu = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            self.page = page
            guard let settings = settings else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.settingsPage = settings }
        }
    }

    /// Pops everything back to the pet.
    func goHome() {
        settingsPage = nil
        page = nil
        showsMenu = false
    }

    #if DEBUG
    /// `-demoScreen menu|talk|history|pet|settings|settings.voice|…` opens a screen at launch
    /// (simctl can't tap), for screenshots.
    func runDemoHook() {
        guard let target = UserDefaults.standard.string(forKey: "demoScreen") else { return }
        let parts = target.split(separator: ".").map(String.init)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            if parts.first == "menu" {
                self.openMenu()
            } else if let page = parts.first.flatMap(Page.init(rawValue:)) {
                self.open(page, settings: parts.count > 1 ? SettingsPage(rawValue: parts[1]) : nil)
            }
        }
    }
    #endif
}
