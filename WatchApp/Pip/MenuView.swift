import SwiftUI

/// The menu: reached from the pet (long press) or the ⋯ button on home.
///
/// watchOS8: `List` + `NavigationLink(destination:tag:selection:)` (watchOS 7+),
/// inside the app's `NavigationView`.
struct MenuView: View {
    @EnvironmentObject private var router: Router
    @EnvironmentObject private var settings: PipSettings

    var body: some View {
        List {
            NavigationLink(destination: TalkView(), tag: Router.Page.talk, selection: $router.page) {
                Label("Talk", systemImage: "mic.fill")
            }
            NavigationLink(destination: HistoryView(), tag: Router.Page.history, selection: $router.page) {
                Label("History", systemImage: "clock")
            }
            NavigationLink(destination: MyPetView(), tag: Router.Page.pet, selection: $router.page) {
                Label("My pet", systemImage: "pawprint")
            }
            NavigationLink(destination: SettingsView(), tag: Router.Page.settings, selection: $router.page) {
                Label("Settings", systemImage: "gearshape")
            }
        }
        .navigationTitle("Menu")
    }
}

/// Ways to ask something: the microphone, the system input sheet, typing, or a quick prompt.
struct TalkView: View {
    @EnvironmentObject private var router: Router
    @EnvironmentObject private var settings: PipSettings
    @EnvironmentObject private var assistant: AssistantModel
    @State private var typed = ""

    private var prompts: [String] {
        settings.quickPrompts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        List {
            Section {
                Button {
                    backHome { assistant.tapCharacter() }
                } label: {
                    Label("Speak", systemImage: "mic.fill")
                }
                Button {
                    backHome { assistant.startDictation() }
                } label: {
                    Label("Dictate or scribble", systemImage: "scribble")
                }
                // watchOS8: tapping a TextField opens the system input sheet.
                TextField("Type to \(settings.displayName)…", text: $typed)
                    .onSubmit {
                        let text = typed
                        typed = ""
                        backHome { assistant.submit(text) }
                    }
            }
            if !prompts.isEmpty {
                Section(header: Text("Quick prompts")) {
                    ForEach(prompts, id: \.self) { prompt in
                        Button {
                            backHome { assistant.submit(prompt) }
                        } label: {
                            Text(prompt).font(.footnote)
                        }
                    }
                }
            }
        }
        .navigationTitle("Talk")
    }

    /// Back to the pet first, so the answer plays on the home screen.
    private func backHome(then action: @escaping () -> Void) {
        router.goHome()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: action)
    }
}
