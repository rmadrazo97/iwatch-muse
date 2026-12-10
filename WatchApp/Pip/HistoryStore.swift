import Foundation

/// One question and its answer, kept on the watch for the History screen.
struct Exchange: Codable, Identifiable, Equatable {
    var id = UUID()
    let date: Date
    let question: String
    let reply: String
}

/// The last few exchanges, newest first. Text only (no audio is stored): a
/// replay asks the relay to speak the text again, or uses the watch's voice.
/// A few KB in `UserDefaults`, so it costs the Series 3 next to nothing.
@MainActor
final class HistoryStore: ObservableObject {
    static let maxEntries = 20
    private static let key = "history"

    @Published private(set) var entries: [Exchange] = []
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: HistoryStore.key),
           let saved = try? JSONDecoder().decode([Exchange].self, from: data) {
            entries = Array(saved.prefix(HistoryStore.maxEntries))
        }
        #if DEBUG
        // `-demoHistory YES` fills the list for screenshots.
        if defaults.bool(forKey: "demoHistory"), entries.isEmpty {
            let now = Date()
            entries = [
                Exchange(date: now.addingTimeInterval(-60), question: "Tell me a joke",
                         reply: "Why did the cloud stay home? It was feeling a little under the weather!"),
                Exchange(date: now.addingTimeInterval(-900), question: "What's the weather like for a walk?",
                         reply: "I can't peek outside, but grab a jacket just in case and enjoy the fresh air!"),
                Exchange(date: now.addingTimeInterval(-7200), question: "Set my mood",
                         reply: "Deep breath in, slow breath out. You're doing great today."),
            ]
        }
        #endif
    }

    func add(question: String, reply: String) {
        entries.insert(Exchange(date: Date(), question: question, reply: reply), at: 0)
        if entries.count > HistoryStore.maxEntries { entries.removeLast(entries.count - HistoryStore.maxEntries) }
        save()
    }

    func clear() {
        entries.removeAll()
        save()
    }

    private func save() {
        if entries.isEmpty {
            defaults.removeObject(forKey: HistoryStore.key)
        } else if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: HistoryStore.key)
        }
    }
}
