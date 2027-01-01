import CryptoKit
import Foundation

/// The one key behind every locked folder. The recovery key is this, written as text.
public struct MasterKey: Equatable, Sendable {
    static let byteCount = 16
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    public let bytes: Data

    public init() {
        bytes = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
    }

    init?(bytes: Data) {
        guard bytes.count == Self.byteCount else { return nil }
        self.bytes = Data(bytes)
    }

    /// Identifies which key a folder needs, without revealing the key.
    public var id: String {
        SHA256.hash(data: Data("padlock-key-id-v1".utf8) + bytes).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// 26 characters of key and 2 of checksum, in groups of four.
    public var recoveryKey: String {
        let text = Self.encode(bytes) + Self.checksum(bytes)
        return stride(from: 0, to: text.count, by: 4).map { start -> String in
            let from = text.index(text.startIndex, offsetBy: start)
            return String(text[from..<text.index(from, offsetBy: 4)])
        }.joined(separator: "-")
    }

    public init(recoveryKey: String) throws {
        let clean = recoveryKey.uppercased().compactMap { ch -> Character? in
            switch ch {
            case "O": return "0"
            case "I", "L": return "1"
            case "-", "–", "—": return nil
            default: return ch.isWhitespace ? nil : ch
            }
        }
        guard clean.count == 28 else { throw PadlockError.badRecoveryKey }
        var buffer = 0, bits = 0
        var out = Data()
        for ch in clean.prefix(26) {
            guard let value = Self.alphabet.firstIndex(of: ch) else { throw PadlockError.badRecoveryKey }
            buffer = (buffer << 5) | value
            bits += 5
            if bits >= 8 {
                bits -= 8
                out.append(UInt8((buffer >> bits) & 0xFF))
                buffer &= (1 << bits) - 1
            }
        }
        guard buffer == 0, out.count == Self.byteCount, String(clean.suffix(2)) == Self.checksum(out) else {
            throw PadlockError.badRecoveryKey
        }
        bytes = out
    }

    /// Each folder gets its own disk password, worked out from the key and the folder's ID.
    func diskPassword(folderID: String) -> String {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: bytes), salt: Data(folderID.utf8),
                               info: Data("padlock-disk-v1".utf8), outputByteCount: 32)
            .withUnsafeBytes { $0.map { String(format: "%02x", $0) }.joined() }
    }

    private static func encode(_ data: Data) -> String {
        var buffer = 0, bits = 0
        var out = ""
        for byte in data {
            buffer = (buffer << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                out.append(alphabet[(buffer >> bits) & 31])
                buffer &= (1 << bits) - 1
            }
        }
        if bits > 0 { out.append(alphabet[(buffer << (5 - bits)) & 31]) }
        return out
    }

    private static func checksum(_ data: Data) -> String {
        let hash = Array(SHA256.hash(data: Data("padlock-checksum-v1".utf8) + data))
        return String([alphabet[Int(hash[0] & 31)], alphabet[Int(hash[1] & 31)]])
    }
}
