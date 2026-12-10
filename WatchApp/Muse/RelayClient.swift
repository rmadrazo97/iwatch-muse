import Foundation

/// One remembered exchange, sent back to the relay as context.
struct Turn: Codable, Equatable {
    enum Role: String, Codable { case user, assistant }
    let role: Role
    let content: String
}

enum RelayError: LocalizedError {
    case badURL
    case http(Int, String?)
    case emptyReply

    var errorDescription: String? {
        switch self {
        case .badURL: return "Relay URL looks wrong. Check Settings."
        case let .http(code, message): return message ?? "Relay said \(code)."
        case .emptyReply: return "Relay sent an empty reply."
        }
    }
}

/// Talks to the relay: `POST {relayURL}/ask` with `{ text, history }`, gets `{ reply }`.
///
/// watchOS8: plain HTTPS request/response through `URLSession` (async `data(for:)`
/// is watchOS 8+). No `URLSessionWebSocketTask`: TN3135 limits low-level
/// networking (WebSockets included) on watchOS to audio-streaming apps.
struct RelayClient {
    var baseURL: String
    var secret: String
    var session: URLSession = .shared

    private struct AskBody: Encodable {
        let text: String
        let history: [Turn]
    }

    private struct AskResponse: Decodable {
        let reply: String?
        let error: String?
    }

    func ask(_ text: String, history: [Turn]) async throws -> String {
        let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: trimmedBase + "/ask"),
              let scheme = url.scheme, scheme == "http" || scheme == "https" else {
            throw RelayError.badURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !secret.isEmpty {
            request.setValue(secret, forHTTPHeaderField: "X-Muse-Secret")
        }
        request.httpBody = try JSONEncoder().encode(AskBody(text: text, history: history))

        let (data, response) = try await session.data(for: request)
        let decoded = try? JSONDecoder().decode(AskResponse.self, from: data)

        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw RelayError.http(http.statusCode, decoded?.error)
        }
        guard let reply = decoded?.reply?.trimmingCharacters(in: .whitespacesAndNewlines),
              !reply.isEmpty else {
            throw RelayError.emptyReply
        }
        return reply
    }
}
