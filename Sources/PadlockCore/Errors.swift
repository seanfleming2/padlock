import Foundation

public enum PadlockError: LocalizedError, Equatable {
    case cancelled
    case badRecoveryKey
    case wrongRecoveryKey
    case keysUnavailable
    case touchIDUnavailable(String)
    /// Fingerprint only is on and the sensor can't be used, so only the recovery key will do.
    case fingerprintUnavailable
    case cannotLock(String)
    case notALockedFolder
    case copyMismatch(String)
    case originalChanged
    case inUse([String])
    case tool(String)

    public var errorDescription: String? {
        switch self {
        case .cancelled: return "Cancelled."
        case .badRecoveryKey: return "That doesn't look like a complete recovery key. Check it for typos."
        case .wrongRecoveryKey: return "That's a valid recovery key, but not the one that's needed here."
        case .keysUnavailable: return "This Mac can't read its saved Padlock key."
        case .touchIDUnavailable(let why): return why
        case .fingerprintUnavailable: return "Touch ID isn't available right now, and Fingerprint only is on."
        case .cannotLock(let why): return why
        case .notALockedFolder: return "This file is damaged or isn't a Padlock folder."
        case .copyMismatch(let path): return "The locked copy didn't match the original at “\(path)”. Nothing was changed."
        case .originalChanged: return "The original folder changed after it was copied, so it wasn't moved to the Trash."
        case .inUse(let apps):
            return apps.isEmpty ? "A file in it is still open." : "It's still being used by \(apps.joined(separator: ", "))."
        case .tool(let why): return why
        }
    }
}
