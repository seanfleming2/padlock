import CoreGraphics
import Foundation

/// Tells Padlock when the Mac's screen locks and unlocks.
public final class ScreenLockWatcher: NSObject {
    private let onLock: () -> Void
    private let onUnlock: () -> Void
    private let center = DistributedNotificationCenter.default()

    public convenience init(onLock: @escaping () -> Void, onUnlock: @escaping () -> Void) {
        self.init(lockName: "com.apple.screenIsLocked", unlockName: "com.apple.screenIsUnlocked", onLock: onLock, onUnlock: onUnlock)
    }

    init(lockName: String, unlockName: String, onLock: @escaping () -> Void, onUnlock: @escaping () -> Void) {
        self.onLock = onLock
        self.onUnlock = onUnlock
        super.init()
        // macOS holds these messages back from apps that aren't in front, which Padlock almost never is
        // when the screen locks. Only "deliver immediately" gets through.
        center.addObserver(self, selector: #selector(locked), name: .init(lockName), object: nil, suspensionBehavior: .deliverImmediately)
        center.addObserver(self, selector: #selector(unlocked), name: .init(unlockName), object: nil, suspensionBehavior: .deliverImmediately)
    }

    deinit { center.removeObserver(self) }

    @objc private func locked() { onLock() }
    @objc private func unlocked() { onUnlock() }

    /// Asks macOS directly, as a backup in case a message is missed.
    public static var isLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
}
