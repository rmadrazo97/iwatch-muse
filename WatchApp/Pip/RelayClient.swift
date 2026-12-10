import Foundation

/// One remembered exchange, sent back to the relay as context.
struct Turn: Codable, Equatable {
    enum Role: String, Codable { case user, assistant }
    let role: Role
    let content: String
}

/// A reply from the relay: the text, plus a natural voice clip when the relay makes one.
struct Answer {
    let reply: String
    /// AAC in an .m4a, ready for `AVAudioPlayer`. Nil means "speak it on the watch".
    let audio: Data?
}

/// A relay voice offered in Settings.
struct RelayVoice: Decodable, Hashable, Identifiable {
    let id: String
    let name: String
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
        let voice: String
        /// The user's pet and the name they gave it; the relay adds its personality.
        let pet: String?
        let name: String?
        /// Optional speech speed and reply length from Settings. Left out
        /// (nil) when they're the defaults, so the request is the same as before.
        var speed: Double? = nil
        var length: String? = nil
    }

    /// The user's pet, sent with every question so the relay can answer in character.
    var petID: String?
    var petName: String?
    /// Speech speed for the relay voice (nil = the relay's normal pace).
    var speed: Double?
    /// "short" for extra-short replies (nil = normal).
    var length: String?

    private struct AskResponse: Decodable {
        let transcript: String?
        let reply: String?
        /// Base64 AAC clip of the reply (optional).
        let audio: String?
        let error: String?

        var audioData: Data? { audio.flatMap { Data(base64Encoded: $0) } }
    }

    private struct VoicesResponse: Decodable {
        let defaultVoice: String?
        let voices: [RelayVoice]?
    }

    /// `voice` is a relay voice id, "" for the relay's default, or "device" for no relay audio.
    func ask(_ text: String, history: [Turn], voice: String) async throws -> Answer {
        var request = try makeRequest(path: "/ask")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(AskBody(text: text, history: history, voice: voice, pet: petID, name: petName,
                                                            speed: speed, length: length))

        let (data, response) = try await session.data(for: request)
        let decoded = try? JSONDecoder().decode(AskResponse.self, from: data)
        try check(response, error: decoded?.error)
        return Answer(reply: try nonEmpty(decoded?.reply), audio: decoded?.audioData)
    }

    /// `GET {relayURL}/voices`: the natural voices the relay can speak with.
    func voices() async throws -> (defaultVoice: String, voices: [RelayVoice]) {
        var request = try makeRequest(path: "/voices")
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        let (data, response) = try await session.data(for: request)
        try check(response, error: nil)
        let decoded = try JSONDecoder().decode(VoicesResponse.self, from: data)
        return (decoded.defaultVoice ?? "", decoded.voices ?? [])
    }

    /// `POST {relayURL}/speak`: a short voice preview clip (nil if the relay has no voice).
    func speak(_ text: String, voice: String) async throws -> Data? {
        var request = try makeRequest(path: "/speak")
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(AskBody(text: text, history: [], voice: voice, pet: petID, name: petName,
                                                            speed: speed))
        let (data, response) = try await session.data(for: request)
        let decoded = try? JSONDecoder().decode(AskResponse.self, from: data)
        try check(response, error: decoded?.error)
        return decoded?.audioData
    }

    /// `POST {relayURL}/ask-audio` with a multipart body (`audio` file + `history`
    /// JSON); the relay transcribes it and answers `{ transcript, reply }`.
    func askAudio(fileURL: URL, history: [Turn], voice: String) async throws -> (transcript: String, answer: Answer) {
        let audio = try Data(contentsOf: fileURL)
        let boundary = "pip-\(UUID().uuidString)"
        var body = Data()
        func append(_ string: String) { body.append(Data(string.utf8)) }
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"history\"\r\n")
        append("Content-Type: application/json\r\n\r\n")
        body.append(try JSONEncoder().encode(history))
        append("\r\n--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"voice\"\r\n\r\n")
        append(voice)
        for (field, value) in [("pet", petID), ("name", petName), ("speed", speed.map { String($0) }), ("length", length)] {
            guard let value = value else { continue }
            append("\r\n--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"\(field)\"\r\n\r\n")
            append(value)
        }
        append("\r\n--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"audio\"; filename=\"question.m4a\"\r\n")
        append("Content-Type: audio/mp4\r\n\r\n")
        body.append(audio)
        append("\r\n--\(boundary)--\r\n")

        var request = try makeRequest(path: "/ask-audio")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let (data, response) = try await session.data(for: request)
        let decoded = try? JSONDecoder().decode(AskResponse.self, from: data)
        try check(response, error: decoded?.error)
        let transcript = decoded?.transcript?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (transcript, Answer(reply: try nonEmpty(decoded?.reply), audio: decoded?.audioData))
    }

    /// Settings → Test connection. `GET /health` says the relay is up (no secret
    /// needed); `GET /voices` then checks the shared secret. Returns the round
    /// trip of the first call in milliseconds.
    func testConnection() async throws -> Int {
        var health = try makeRequest(path: "/health")
        health.httpMethod = "GET"
        health.timeoutInterval = 8
        let started = Date()
        let (_, healthResponse) = try await session.data(for: health)
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        try check(healthResponse, error: nil)
        var authed = try makeRequest(path: "/voices")
        authed.httpMethod = "GET"
        authed.timeoutInterval = 8
        let (data, response) = try await session.data(for: authed)
        if let http = response as? HTTPURLResponse, http.statusCode == 401 {
            throw RelayError.http(401, "Reachable, but the shared secret is wrong.")
        }
        struct ErrorBody: Decodable { let error: String? }
        try check(response, error: (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error)
        return ms
    }

    /// `POST {relayURL}/warmup`, sent when recording starts so the relay's
    /// speech engine is awake by the time the clip arrives. Errors are ignored.
    func warmUp() async {
        guard var request = try? makeRequest(path: "/warmup") else { return }
        request.timeoutInterval = 5
        _ = try? await session.data(for: request)
    }

    /// `GET {relayURL}/pets`: the pet catalog (names, colours, voices; no art).
    func pets() async throws -> [Pet] {
        struct PetsResponse: Decodable { let pets: [Pet] }
        var request = try makeRequest(path: "/pets")
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        let (data, response) = try await session.data(for: request)
        try check(response, error: nil)
        return try JSONDecoder().decode(PetsResponse.self, from: data).pets
    }

    /// `GET {relayURL}/pets/<id>/pack`: one pet's art pack, as raw JSON to cache.
    func petPack(id: String) async throws -> Data {
        var request = try makeRequest(path: "/pets/\(id)/pack")
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        let (data, response) = try await session.data(for: request)
        try check(response, error: nil)
        return data
    }

    /// `GET {relayURL}/pets/<id>/thumb`: the picker still (a small JPEG).
    func petThumb(id: String) async throws -> Data {
        var request = try makeRequest(path: "/pets/\(id)/thumb")
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        let (data, response) = try await session.data(for: request)
        try check(response, error: nil)
        return data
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
            request.setValue(secret, forHTTPHeaderField: "X-Pip-Secret")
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
