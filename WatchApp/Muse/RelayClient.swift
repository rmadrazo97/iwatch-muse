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

/// Talks to the relay: `POST {relayURL}/ask` with `{ text, history }`, gets `{ reply }`,
/// and `POST {relayURL}/ask-audio` with a recording, gets `{ transcript, reply }`.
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

    private struct AudioResponse: Decodable {
        let transcript: String?
        let reply: String?
        let error: String?
    }

    func ask(_ text: String, history: [Turn]) async throws -> String {
        var request = try makeRequest(path: "/ask")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(AskBody(text: text, history: history))

        let (data, response) = try await session.data(for: request)
        let decoded = try? JSONDecoder().decode(AskResponse.self, from: data)
        try check(response, error: decoded?.error)
        return try nonEmpty(decoded?.reply)
    }

    /// `POST {relayURL}/ask-audio` with a multipart body (`audio` file + `history`
    /// JSON); the relay transcribes it and answers `{ transcript, reply }`.
    func askAudio(fileURL: URL, history: [Turn]) async throws -> (transcript: String, reply: String) {
        let audio = try Data(contentsOf: fileURL)
        let boundary = "muse-\(UUID().uuidString)"
        var body = Data()
        func append(_ string: String) { body.append(Data(string.utf8)) }
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"history\"\r\n")
        append("Content-Type: application/json\r\n\r\n")
        body.append(try JSONEncoder().encode(history))
        append("\r\n--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"audio\"; filename=\"question.m4a\"\r\n")
        append("Content-Type: audio/mp4\r\n\r\n")
        body.append(audio)
        append("\r\n--\(boundary)--\r\n")

        var request = try makeRequest(path: "/ask-audio")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let (data, response) = try await session.data(for: request)
        let decoded = try? JSONDecoder().decode(AudioResponse.self, from: data)
        try check(response, error: decoded?.error)
        let transcript = decoded?.transcript?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (transcript, try nonEmpty(decoded?.reply))
    }

    /// `POST {relayURL}/warmup`, sent when recording starts so the relay's
    /// speech engine is awake by the time the clip arrives. Errors are ignored.
    func warmUp() async {
        guard var request = try? makeRequest(path: "/warmup") else { return }
        request.timeoutInterval = 5
        _ = try? await session.data(for: request)
    }

    private func makeRequest(path: String) throws -> URLRequest {
        let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: trimmedBase + path),
              let scheme = url.scheme, scheme == "http" || scheme == "https" else {
            throw RelayError.badURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        if !secret.isEmpty {
            request.setValue(secret, forHTTPHeaderField: "X-Muse-Secret")
        }
        return request
    }

    private func check(_ response: URLResponse, error: String?) throws {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw RelayError.http(http.statusCode, error)
        }
    }

    private func nonEmpty(_ reply: String?) throws -> String {
        guard let reply = reply?.trimmingCharacters(in: .whitespacesAndNewlines), !reply.isEmpty else {
            throw RelayError.emptyReply
        }
        return reply
    }
}
