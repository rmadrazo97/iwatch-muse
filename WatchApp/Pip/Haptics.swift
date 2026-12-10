import WatchKit

/// Every haptic in the app goes through here, so Settings → Feel → Haptics can turn them off.
enum Haptics {
    static func play(_ type: WKHapticType) {
        let enabled = UserDefaults.standard.object(forKey: PipSettings.Key.haptics) as? Bool ?? true
        guard enabled else { return }
        WKInterfaceDevice.current().play(type)
    }
}
