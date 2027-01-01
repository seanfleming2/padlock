import Foundation

/// A listing of a folder, used to prove the locked copy matches and that the original hasn't changed since.
public struct FolderSnapshot: Equatable {
    enum Kind: Equatable { case folder, file, link }
    struct Entry: Equatable {
        let kind: Kind
        let size: Int64
        let modified: TimeInterval
    }

    let entries: [String: Entry]
    public var totalBytes: Int64 { entries.values.reduce(0) { $0 + $1.size } }

    /// Items macOS adds to any disk by itself. Only skipped at the top level.
    static let systemItems: Set<String> = [".fseventsd", ".Spotlight-V100", ".Trashes", ".TemporaryItems",
                                           ".DocumentRevisions-V100", ".metadata_never_index"]

    public init(of root: URL) throws {
        var found: [String: Entry] = [:]
        func walk(_ path: String) throws {
            let full = path.isEmpty ? root.path : root.path + "/" + path
            for name in try FileManager.default.contentsOfDirectory(atPath: full) {
                if name == ".DS_Store" || (path.isEmpty && Self.systemItems.contains(name)) { continue }
                let child = path.isEmpty ? name : path + "/" + name
                var info = stat()
                guard lstat(root.path + "/" + child, &info) == 0 else {
                    throw PadlockError.cannotLock("Padlock couldn't read “\(child)”.")
                }
                let modified = TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9
                switch info.st_mode & S_IFMT {
                case S_IFDIR:
                    found[child] = Entry(kind: .folder, size: 0, modified: modified)
                    try walk(child)
                case S_IFREG: found[child] = Entry(kind: .file, size: info.st_size, modified: modified)
                case S_IFLNK: found[child] = Entry(kind: .link, size: 0, modified: modified)
                default: throw PadlockError.cannotLock("“\(child)” is a special system file that can't be locked.")
                }
            }
        }
        try walk("")
        entries = found
    }

    /// Compares every file byte for byte. Throws at the first difference.
    static func verify(original: URL, snapshot: FolderSnapshot, copy: URL) throws {
        let copied = try FolderSnapshot(of: copy)
        for (path, entry) in snapshot.entries {
            guard let other = copied.entries[path], other.kind == entry.kind, other.size == entry.size else {
                throw PadlockError.copyMismatch(path)
            }
            let a = original.path + "/" + path, b = copy.path + "/" + path
            switch entry.kind {
            case .folder: break
            case .link:
                guard try FileManager.default.destinationOfSymbolicLink(atPath: a) ==
                        FileManager.default.destinationOfSymbolicLink(atPath: b) else { throw PadlockError.copyMismatch(path) }
            case .file:
                guard try sameContents(a, b), resourceFork(a) == resourceFork(b) else { throw PadlockError.copyMismatch(path) }
            }
        }
        if let extra = copied.entries.keys.first(where: { snapshot.entries[$0] == nil }) {
            throw PadlockError.copyMismatch(extra)
        }
    }

    private static func sameContents(_ a: String, _ b: String) throws -> Bool {
        let one = try FileHandle(forReadingFrom: URL(fileURLWithPath: a))
        let two = try FileHandle(forReadingFrom: URL(fileURLWithPath: b))
        defer { try? one.close(); try? two.close() }
        while true {
            let same: Bool? = try autoreleasepool {
                let x = try one.read(upToCount: 4 << 20) ?? Data()
                let y = try two.read(upToCount: 4 << 20) ?? Data()
                if x != y { return false }
                return x.isEmpty ? true : nil
            }
            if let same { return same }
        }
    }

    private static func resourceFork(_ path: String) -> Data? {
        try? Data(contentsOf: URL(fileURLWithPath: path + "/..namedfork/rsrc"))
    }
}
