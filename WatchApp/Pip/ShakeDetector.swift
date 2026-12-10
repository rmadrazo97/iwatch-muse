import CoreMotion

/// Notices a wrist shake with the accelerometer. Runs only while the home
/// screen is visible and Settings → Feel → Shake is on, at 10 Hz, so the
/// Series 3 barely notices.
///
/// watchOS8: `CMMotionManager` accelerometer updates are available since watchOS 2.
final class ShakeDetector: ObservableObject {
    private let manager = CMMotionManager()
    private var lastShake = Date.distantPast
    var onShake: (() -> Void)?

    func start() {
        guard manager.isAccelerometerAvailable, !manager.isAccelerometerActive else { return }
        manager.accelerometerUpdateInterval = 0.1
        manager.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
            guard let self = self, let a = data?.acceleration else { return }
            // At rest the magnitude is about 1 g; a brisk shake goes well past 2.5 g.
            let magnitude = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
            let now = Date()
            if magnitude > 2.5, now.timeIntervalSince(self.lastShake) > 2 {
                self.lastShake = now
                self.onShake?()
            }
        }
    }

    func stop() {
        if manager.isAccelerometerActive { manager.stopAccelerometerUpdates() }
    }
}
