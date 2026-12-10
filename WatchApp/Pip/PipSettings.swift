import Foundation
import AVFoundation

/// User settings, persisted in `UserDefaults`.
///
/// watchOS8: plain `ObservableObject` + `@Published`, not the `@Observable`
/// macro (watchOS 10+).
final class PipSettings: ObservableObject {
    enum Key {
        static let relayURL = "relayURL"
        static let name = "characterName"
        static let voice = "voiceIdentifier"
        static let pet = "petId"
        static let secret = "relaySecret"
        static let relayVoice = "relayVoice"
        static let speechSpeed = "speechSpeed"
        static let speaksReplies = "speaksReplies"
        static let replyLength = "replyLength"
        static let textSize = "textSize"
        static let haptics = "haptics"
        static let wristReactions = "wristReactions"
        static let shakeReactions = "shakeReactions"
        static let quickPrompts = "quickPrompts"
    }

    /// `relayVoice` value meaning "no relay audio, speak on the watch".
    static let deviceVoice = "device"

    /// How fast replies are spoken.
    enum SpeechSpeed: String, CaseIterable, Identifiable {
        case slow, normal, fast
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
        /// Sent to the relay (Kokoro's speed, 1.0 = normal).
        var relayValue: Double {
            switch self {
            case .slow: return 0.85
            case .normal: return 1.0
            case .fast: return 1.2
            }
        }
        /// For the watch's own voice (`AVSpeechUtterance.rate`).
        var utteranceRate: Float {
            AVSpeechUtteranceDefaultSpeechRate * Float(relayValue)
        }
    }

    enum ReplyLength: String, CaseIterable, Identifiable {
        case short, normal
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }

    enum TextSize: String, CaseIterable, Identifiable {
        case small, medium, large
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }

    static let defaultQuickPrompts = [
        "What's the weather like for a walk?",
        "Tell me a joke",
        "Set my mood",
    ]

    private let defaults: UserDefaults

    @Published var relayURL: String { didSet { defaults.set(relayURL, forKey: Key.relayURL) } }
    @Published var characterName: String { didSet { defaults.set(characterName, forKey: Key.name) } }
    /// Empty string means "system default voice for the current language".
    @Published var voiceIdentifier: String { didSet { defaults.set(voiceIdentifier, forKey: Key.voice) } }
    /// The chosen pet's id, or nil before onboarding.
    @Published var petID: String? { didSet { defaults.set(petID, forKey: Key.pet) } }
    /// Natural voice made by the relay: a relay voice id, "" for the relay's
    /// default, or `deviceVoice` for the watch's own voice.
    @Published var relayVoice: String { didSet { defaults.set(relayVoice, forKey: Key.relayVoice) } }
    /// Optional shared secret sent as `X-Pip-Secret`. Empty means none.
    /// Never shown on screen; Settings only says whether one is set.
    @Published var relaySecret: String { didSet { defaults.set(relaySecret, forKey: Key.secret) } }
    @Published var speechSpeed: SpeechSpeed { didSet { defaults.set(speechSpeed.rawValue, forKey: Key.speechSpeed) } }
    /// Off = text-only replies (no relay audio, no watch voice).
    @Published var speaksReplies: Bool { didSet { defaults.set(speaksReplies, forKey: Key.speaksReplies) } }
    @Published var replyLength: ReplyLength { didSet { defaults.set(replyLength.rawValue, forKey: Key.replyLength) } }
    @Published var textSize: TextSize { didSet { defaults.set(textSize.rawValue, forKey: Key.textSize) } }
    @Published var haptics: Bool { didSet { defaults.set(haptics, forKey: Key.haptics) } }
    /// The pet wakes up and says hi when you raise your wrist.
    @Published var wristReactions: Bool { didSet { defaults.set(wristReactions, forKey: Key.wristReactions) } }
    /// The pet gets dizzy when you shake your wrist.
    @Published var shakeReactions: Bool { didSet { defaults.set(shakeReactions, forKey: Key.shakeReactions) } }
    /// One-tap questions on the Talk screen.
    @Published var quickPrompts: [String] { didSet { defaults.set(quickPrompts, forKey: Key.quickPrompts) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        relayURL = defaults.string(forKey: Key.relayURL) ?? "http://192.168.1.20:8787"
        characterName = defaults.string(forKey: Key.name) ?? "Pip"
        voiceIdentifier = defaults.string(forKey: Key.voice) ?? ""
        petID = defaults.string(forKey: Key.pet)
        relaySecret = defaults.string(forKey: Key.secret) ?? ""
        relayVoice = defaults.string(forKey: Key.relayVoice) ?? ""
        speechSpeed = defaults.string(forKey: Key.speechSpeed).flatMap(SpeechSpeed.init(rawValue:)) ?? .normal
        speaksReplies = defaults.object(forKey: Key.speaksReplies) as? Bool ?? true
        replyLength = defaults.string(forKey: Key.replyLength).flatMap(ReplyLength.init(rawValue:)) ?? .normal
        textSize = defaults.string(forKey: Key.textSize).flatMap(TextSize.init(rawValue:)) ?? .medium
        haptics = defaults.object(forKey: Key.haptics) as? Bool ?? true
        wristReactions = defaults.object(forKey: Key.wristReactions) as? Bool ?? true
        shakeReactions = defaults.object(forKey: Key.shakeReactions) as? Bool ?? false
        let prompts = defaults.stringArray(forKey: Key.quickPrompts) ?? []
        quickPrompts = prompts.isEmpty ? PipSettings.defaultQuickPrompts : prompts
    }

    /// A client for the configured relay that answers as the chosen pet.
    func relayClient() -> RelayClient {
        var client = RelayClient(baseURL: relayURL, secret: relaySecret)
        client.petID = petID
        client.petName = displayName
        client.speed = speechSpeed == .normal ? nil : speechSpeed.relayValue
        client.length = replyLength == .normal ? nil : replyLength.rawValue
        return client
    }

    /// The relay voice to ask for: "device" when replies are text-only, so the relay skips its voice.
    var requestedVoice: String {
        speaksReplies ? relayVoice : PipSettings.deviceVoice
    }

    var displayName: String {
        let trimmed = characterName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Pip" : trimmed
    }

    var hasSecret: Bool { !relaySecret.isEmpty }

    /// Puts voice, reply, feel and prompt preferences back to their defaults.
    /// Keeps the pet, its name and the connection.
    func resetPreferences() {
        relayVoice = ""
        voiceIdentifier = ""
        speechSpeed = .normal
        speaksReplies = true
        replyLength = .normal
        textSize = .medium
        haptics = true
        wristReactions = true
        shakeReactions = false
        quickPrompts = PipSettings.defaultQuickPrompts
    }

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    /// Voices offered in Settings: those matching the device language, sorted by name.
    static func availableVoices() -> [AVSpeechSynthesisVoice] {
        // watchOS8: `Locale.languageCode` (deprecated in 9, replacement is watchOS 9+).
        let lang = Locale.current.languageCode ?? "en"
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(lang) }
            .sorted { $0.name < $1.name }
    }
}
