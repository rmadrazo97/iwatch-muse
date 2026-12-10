import SwiftUI

/// The last exchanges (newest first). Tap one to read it and play it again.
struct HistoryView: View {
    @EnvironmentObject private var history: HistoryStore
    @EnvironmentObject private var assistant: AssistantModel
    @State private var confirmsClear = false

    var body: some View {
        List {
            if history.entries.isEmpty {
                Text("No chats yet. Double-tap your pet to talk.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            ForEach(history.entries) { entry in
                NavigationLink(destination: HistoryDetailView(entry: entry)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.question)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        Text(entry.reply)
                            .lineLimit(2)
                        Text(HistoryView.age(of: entry.date))
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
            if !history.entries.isEmpty {
                Button(role: .destructive) {
                    confirmsClear = true
                } label: {
                    Label("Clear history", systemImage: "trash")
                }
            }
        }
        .navigationTitle("History")
        // watchOS8: `alert(_:isPresented:actions:message:)` is watchOS 8+.
        .alert("Clear history?", isPresented: $confirmsClear) {
            Button("Clear", role: .destructive) { assistant.clearConversation() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your pet also forgets the conversation.")
        }
    }

    private static let formatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter
    }()

    static func age(of date: Date) -> String {
        formatter.localizedString(for: date, relativeTo: Date())
    }
}

/// One exchange: what you asked, what the pet said, and buttons to hear it again or ask again.
struct HistoryDetailView: View {
    let entry: Exchange
    @EnvironmentObject private var router: Router
    @EnvironmentObject private var assistant: AssistantModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text("You: \(entry.question)")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                Text(entry.reply)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    backHome { assistant.replay(entry) }
                } label: {
                    Label("Play", systemImage: "play.fill")
                }
                Button {
                    backHome { assistant.submit(entry.question) }
                } label: {
                    Label("Ask again", systemImage: "arrow.clockwise")
                }
            }
        }
        .navigationTitle(HistoryView.age(of: entry.date))
    }

    private func backHome(then action: @escaping () -> Void) {
        router.goHome()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: action)
    }
}
