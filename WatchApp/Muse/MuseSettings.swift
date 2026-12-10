import Foundation
import AVFoundation

/// The character's colour scheme ("look"). Users pick one in Settings.
enum Look: String, CaseIterable, Identifiable {
    case mint, peach, lilac

    var id: String { rawValue }
    var title: String {
        switch self {
        case .mint: return "Mint"
        case .peach: return "Peach"
        case .lilac: return "Lilac"
        }
    }
}

/// User settings, persisted in `UserDefaults`.
///
/// watchOS8: plain `ObservableObject` + `@Published`, not the `@Observable`
/// macro (watchOS 10+).
final class MuseSettings: ObservableObject {
    private enum Key {
        static let relayURL = "relayURL"
        static let name = "characterName"
        static let voice = "voiceIdentifier"
        static let look = "look"
        static let secret = "relaySecret"
        static let relayVoice = "relayVoice"
    }

    /// `relayVoice` value meaning "no relay audio, speak on the watch".
    static let deviceVoice = "device"

    private let defaults: UserDefaults

    @Published var relayURL: String { didSet { defaults.set(relayURL, forKey: Key.relayURL) } }
    @Published var characterName: String { didSet { defaults.set(characterName, forKey: Key.name) } }
    /// Empty string means "system default voice for the current language".
    @Published var voiceIdentifier: String { didSet { defaults.set(voiceIdentifier, forKey: Key.voice) } }
    @Published var look: Look { didSet { defaults.set(look.rawValue, forKey: Key.look) } }
    /// Natural voice made by the relay: a relay voice id, "" for the relay's
    /// default, or `deviceVoice` for the watch's own voice.
    @Published var relayVoice: String { didSet { defaults.set(relayVoice, forKey: Key.relayVoice) } }
    /// Optional shared secret sent as `X-Muse-Secret`. Empty means none.
    @Published var relaySecret: String { didSet { defaults.set(relaySecret, forKey: Key.secret) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        relayURL = defaults.string(forKey: Key.relayURL) ?? "http://192.168.1.20:8787"
        characterName = defaults.string(forKey: Key.name) ?? "Pip"
        voiceIdentifier = defaults.string(forKey: Key.voice) ?? ""
        look = Look(rawValue: defaults.string(forKey: Key.look) ?? "") ?? .mint
        relaySecret = defaults.string(forKey: Key.secret) ?? ""
        relayVoice = defaults.string(forKey: Key.relayVoice) ?? ""
    }

    var displayName: String {
        let trimmed = characterName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Pip" : trimmed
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
