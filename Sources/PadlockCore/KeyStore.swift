import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// Keeps the master key on this Mac, sealed so that only the security chip can open it,
/// and only after a fingerprint (or, unless Fingerprint only is on, the Mac's login password).
public final class KeyStore {
    private struct Saved: Codable {
        var version = 1
        /// Which key new folders use. Not secret; lets Padlock check a typed recovery key.
        var mainKeyID: String
        var fingerprintOnly: Bool
        var chipKey: Data
        var senderKey: Data
        var sealed: Data
    }

    private let file: URL
    private let requiresTouch: Bool

    public static var defaultFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Padlock/keys.json")
    }

    public init(file: URL = KeyStore.defaultFile) {
        self.file = file
        requiresTouch = true
    }

    /// For tests, which can't touch the sensor. Not visible outside this module.
    init(file: URL, requiresTouch: Bool) {
        self.file = file
        self.requiresTouch = requiresTouch
    }

    public var exists: Bool { FileManager.default.fileExists(atPath: file.path) }

    private var saved: Saved? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
    }

    public var mainKeyID: String? { saved?.mainKeyID }

    /// Nil until the first folder is locked.
    public var fingerprintOnly: Bool? { saved?.fingerprintOnly }

    public static var canUseFingerprint: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    private func accessControl(fingerprintOnly: Bool) throws -> SecAccessControl {
        var flags: SecAccessControlCreateFlags = [.privateKeyUsage]
        // "CurrentSet" also shuts out fingerprints added later, which the login password would allow.
        if requiresTouch { flags.insert(fingerprintOnly ? .biometryCurrentSet : .userPresence) }
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags, nil) else {
            throw PadlockError.touchIDUnavailable("This Mac couldn't create a Touch ID key.")
        }
        return access
    }

    /// Saves the keys. The first is used for new folders; any others came from another Mac.
    public func save(_ keys: [MasterKey], fingerprintOnly: Bool) throws {
        guard let main = keys.first else { throw PadlockError.keysUnavailable }
        guard SecureEnclave.isAvailable else {
            throw PadlockError.touchIDUnavailable("Padlock needs a Mac with Touch ID or an Apple chip.")
        }
        let chip = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: accessControl(fingerprintOnly: fingerprintOnly))
        let sender = P256.KeyAgreement.PrivateKey()
        let key = Self.sealingKey(try sender.sharedSecretFromKeyAgreement(with: chip.publicKey))
        let sealed = try AES.GCM.seal(JSONEncoder().encode(keys.map(\.bytes)), using: key)
        let saved = Saved(mainKeyID: main.id, fingerprintOnly: fingerprintOnly, chipKey: chip.dataRepresentation, senderKey: sender.publicKey.x963Representation,
                          sealed: sealed.combined!)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // An unreadable old file may still matter, so keep one. But not with Fingerprint only:
        // the old file could be opened with the login password.
        let old = file.appendingPathExtension("previous")
        if FileManager.default.fileExists(atPath: old.path) { try FileManager.default.removeItem(at: old) }
        if exists, !fingerprintOnly { try FileManager.default.copyItem(at: file, to: old) }
        try JSONEncoder().encode(saved).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// Asks for the fingerprint, then returns the keys.
    public func load(reason: String) async throws -> [MasterKey] {
        guard let saved else { throw PadlockError.keysUnavailable }
        let context = LAContext()
        if requiresTouch {
            context.localizedReason = reason
            do {
                _ = try await context.evaluateAccessControl(accessControl(fingerprintOnly: saved.fingerprintOnly), operation: .useKeyKeyExchange, localizedReason: reason)
            } catch let error as LAError {
                switch error.code {
                case .userCancel, .appCancel, .systemCancel: throw PadlockError.cancelled
                case .biometryNotAvailable, .biometryNotEnrolled, .biometryLockout:
                    throw saved.fingerprintOnly ? PadlockError.fingerprintUnavailable : .touchIDUnavailable(error.localizedDescription)
                default: throw PadlockError.touchIDUnavailable(error.localizedDescription)
                }
            }
        }
        defer { context.invalidate() }
        do {
            let chip = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: saved.chipKey, authenticationContext: context)
            let sender = try P256.KeyAgreement.PublicKey(x963Representation: saved.senderKey)
            let key = Self.sealingKey(try chip.sharedSecretFromKeyAgreement(with: sender))
            let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: saved.sealed), using: key)
            let keys = try JSONDecoder().decode([Data].self, from: plain).compactMap(MasterKey.init(bytes:))
            guard !keys.isEmpty else { throw PadlockError.keysUnavailable }
            return keys
        } catch {
            // Typical after moving to a new Mac, or after fingerprints change with Fingerprint only on.
            throw PadlockError.keysUnavailable
        }
    }

    private static func sealingKey(_ secret: SharedSecret) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Data("padlock-keystore-v1".utf8), outputByteCount: 32)
    }
}
