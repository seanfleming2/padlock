import Foundation

/// A `.padlock` file: a small info file next to an encrypted disk image. Finder shows it as one file.
public struct LockedFolder: Equatable, Sendable {
    struct Info: Codable, Equatable, Sendable {
        var format = 1
        let id: String
        let name: String
        let keyID: String
    }

    public static let fileExtension = "padlock"
    private static let imageName = "contents.sparsebundle"

    public let url: URL
    let info: Info
    public var keyID: String { info.keyID }
    public var name: String { url.deletingPathExtension().lastPathComponent }
    private var image: URL { url.appendingPathComponent(Self.imageName) }

    public init(url: URL) throws {
        guard let data = try? Data(contentsOf: url.appendingPathComponent("info.json")),
              let info = try? JSONDecoder().decode(Info.self, from: data), info.format == 1,
              FileManager.default.fileExists(atPath: url.appendingPathComponent(Self.imageName).path) else {
            throw PadlockError.notALockedFolder
        }
        self.url = url
        self.info = info
    }

    // MARK: Locking a folder

    /// Folders that would break the Mac or the account if they were swapped for a file.
    public static func checkCanLock(_ folder: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isVolumeKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw PadlockError.cannotLock("Padlock can only lock folders.")
        }
        guard values.isPackage != true else { throw PadlockError.cannotLock("“\(folder.lastPathComponent)” is an app or document, not a folder.") }
        guard values.isVolume != true else { throw PadlockError.cannotLock("Padlock can't lock a whole disk.") }
        let path = folder.resolvingSymlinksInPath().standardizedFileURL.path
        let homePath = home.resolvingSymlinksInPath().standardizedFileURL.path
        let standard = ["Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public", "Applications"]
        let blocked = Set(standard.map { homePath + "/" + $0 })
        let system = ["/System", "/Library", "/Applications", "/usr", "/bin", "/sbin", "/private/etc", "/private/var/db"]
        if homePath == path || homePath.hasPrefix(path + "/") || blocked.contains(path) || path.hasPrefix(homePath + "/Library/")
            || system.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            throw PadlockError.cannotLock("macOS needs “\(folder.lastPathComponent)”, so it can't be locked. Lock a folder inside it instead.")
        }
    }

    /// Ignores the hidden file Finder leaves behind, so a folder that looks empty counts as empty.
    public static func isEmpty(_ folder: URL) throws -> Bool {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).allSatisfy { $0 == ".DS_Store" }
    }

    /// Makes the locked copy next to the original and proves it matches. The original isn't touched.
    public static func create(from folder: URL, key: MasterKey) throws -> (locked: LockedFolder, original: FolderSnapshot) {
        let made = try start(from: folder, key: key, spares: nil)
        made.finish()
        return (made.locked, made.original)
    }

    /// Like `create`, but returns as soon as the copy is proven good. `finish` then closes the disk it was
    /// checked through, and must be called before the locked file is opened. It can run in the background.
    public static func start(from folder: URL, key: MasterKey, spares: URL?) throws
        -> (locked: LockedFolder, original: FolderSnapshot, finish: @Sendable () -> Void) {
        let files = FileManager.default
        let snapshot = try FolderSnapshot(of: folder)
        let parent = folder.deletingLastPathComponent()
        if let free = try parent.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           free > 0, free < snapshot.totalBytes + snapshot.totalBytes / 10 + 200_000_000 {
            throw PadlockError.cannotLock("There isn't enough free space to make a locked copy of “\(folder.lastPathComponent)”.")
        }

        // The size is only a ceiling. The file takes up what its contents need.
        let gigabytes = max(spareGigabytes, snapshot.totalBytes / 1_000_000_000 * 4)
        if let spares, gigabytes == spareGigabytes, let (id, working) = takeSpare(from: spares, key: key, into: parent) {
            do { return try fill(working, id: id, from: folder, snapshot: snapshot, key: key) } catch is SpareUnusable {}
        }
        let id = UUID().uuidString
        let working = parent.appendingPathComponent(".padlock-\(id)")
        do {
            try makeDisk(in: working, id: id, key: key, gigabytes: gigabytes)
        } catch {
            try? files.removeItem(at: working)
            throw error
        }
        do { return try fill(working, id: id, from: folder, snapshot: snapshot, key: key) }
        catch let error as SpareUnusable { throw error.reason }
    }

    /// The prepared disk wouldn't open. Nothing of the person's was in it yet.
    private struct SpareUnusable: Error { let reason: Error }

    private static func fill(_ working: URL, id: String, from folder: URL, snapshot: FolderSnapshot, key: MasterKey) throws
        -> (locked: LockedFolder, original: FolderSnapshot, finish: @Sendable () -> Void) {
        let files = FileManager.default
        let password = Data(key.diskPassword(folderID: id).utf8)
        let mount = files.temporaryDirectory.appendingPathComponent("padlock-\(id)")
        let image = working.appendingPathComponent(imageName)
        var mounted = false
        var finished = false
        defer {
            if !finished {
                if mounted { _ = try? Shell.run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }
                try? files.removeItem(at: mount)
                try? files.removeItem(at: working)
            }
        }
        try files.createDirectory(at: mount, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do { try attach(image, password, ["-nobrowse", "-mountpoint", mount.path]) } catch { throw SpareUnusable(reason: error) }
        mounted = true
        try rename(disk: mount, to: volumeName(folder.lastPathComponent))
        try check(Shell.run("/usr/bin/ditto", [folder.path, mount.path]))
        chmod(mount.path, 0o700)
        // Keeps file names and contents out of this Mac's search index.
        files.createFile(atPath: mount.appendingPathComponent(".metadata_never_index").path, contents: nil)
        try detachRetrying(mount.path)
        mounted = false

        // Open it again from scratch, so this checks what was really saved.
        try attach(image, password, ["-nobrowse", "-readonly", "-mountpoint", mount.path])
        mounted = true
        try FolderSnapshot.verify(original: folder, snapshot: snapshot, copy: mount)

        let info = Info(id: id, name: folder.lastPathComponent, keyID: key.id)
        try JSONEncoder().encode(info).write(to: working.appendingPathComponent("info.json"), options: .atomic)
        let final = freeName(for: folder.lastPathComponent, in: parentOf(working))
        try files.moveItem(at: working, to: final)
        finished = true
        let locked = try LockedFolder(url: final)
        locked.protectFromDeletion()
        return (locked, snapshot, {
            // It's read-only and already checked, so forcing it shut can't lose anything.
            if (try? detachRetrying(mount.path)) == nil {
                _ = try? Shell.run("/usr/bin/hdiutil", ["detach", mount.path, "-force"])
            }
            try? FileManager.default.removeItem(at: mount)
        })
    }

    private static func parentOf(_ url: URL) -> URL { url.deletingLastPathComponent() }

    private static func rename(disk mount: URL, to name: String) throws {
        var disk = mount
        var values = URLResourceValues()
        values.volumeName = name
        do { try disk.setResourceValues(values) } catch {
            try check(Shell.run("/usr/sbin/diskutil", ["rename", mount.path, name]))
        }
    }

    private static func makeDisk(in folder: URL, id: String, key: MasterKey, gigabytes: Int64) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try check(Shell.run("/usr/bin/hdiutil", ["create", "-quiet", "-size", "\(gigabytes)g", "-type", "SPARSEBUNDLE", "-fs", "APFS",
                                                 "-volname", "Locked Folder", "-encryption", "AES-256", "-stdinpass",
                                                 folder.appendingPathComponent(imageName).path],
                            input: Data(key.diskPassword(folderID: id).utf8)))
    }

    // MARK: Preparing ahead

    private static let spareGigabytes: Int64 = 200

    /// Keeps one empty encrypted disk ready, because making one is the slowest part of locking.
    /// It's named `<key ID>_<folder ID>` and holds nothing until it's used.
    public static func prepareSpare(in spares: URL, key: MasterKey) {
        let files = FileManager.default
        try? files.createDirectory(at: spares, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let existing = (try? files.contentsOfDirectory(at: spares, includingPropertiesForKeys: nil)) ?? []
        if existing.contains(where: { $0.lastPathComponent.hasPrefix(key.id + "_") }) { return }
        // Left over from an interrupted run, or made for a key that's no longer used.
        existing.forEach { try? files.removeItem(at: $0) }
        let id = UUID().uuidString
        let making = spares.appendingPathComponent("making-\(id)")
        do {
            try makeDisk(in: making, id: id, key: key, gigabytes: spareGigabytes)
            try files.moveItem(at: making, to: spares.appendingPathComponent("\(key.id)_\(id)"))
        } catch { try? files.removeItem(at: making) }
    }

    /// Moving it out is a single step, so two locks can never get the same one.
    private static func takeSpare(from spares: URL, key: MasterKey, into parent: URL) -> (id: String, working: URL)? {
        let files = FileManager.default
        func disk(_ url: URL) -> NSObject? { (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject }
        guard let from = disk(spares), from == disk(parent),
              let spare = (try? files.contentsOfDirectory(at: spares, includingPropertiesForKeys: nil))?
                .first(where: { $0.lastPathComponent.hasPrefix(key.id + "_") }) else { return nil }
        let id = String(spare.lastPathComponent.dropFirst(key.id.count + 1))
        guard UUID(uuidString: id) != nil else { return nil }
        let working = parent.appendingPathComponent(".padlock-\(id)")
        do { try files.moveItem(at: spare, to: working) } catch { return nil }
        return (id, working)
    }

    /// Moves the original to the Trash, unless anything in it changed since it was copied.
    public static func trashOriginal(_ folder: URL, ifStill snapshot: FolderSnapshot) throws {
        guard try FolderSnapshot(of: folder) == snapshot else { throw PadlockError.originalChanged }
        try FileManager.default.trashItem(at: folder, resultingItemURL: nil)
    }

    // MARK: Opening and closing

    /// Opens the folder as a disk in Finder and returns where it is.
    public func open(with key: MasterKey) throws -> URL {
        guard key.id == keyID else { throw PadlockError.wrongRecoveryKey }
        // Covers files locked by an older version, or that lost the rule when they were copied.
        protectFromDeletion()
        if let already = openLocation() { return already }
        let result = try Self.attach(image, Data(key.diskPassword(folderID: info.id).utf8), [])
        guard let mount = result else { throw PadlockError.tool("macOS opened the folder but didn't say where.") }
        return URL(fileURLWithPath: mount)
    }

    /// Tells macOS to refuse to trash, move or rename the locked file without an administrator's approval.
    /// Saving inside it still works. Disks that don't support permissions (such as exFAT) can't do this.
    @discardableResult
    func protectFromDeletion() -> Bool {
        (try? Shell.run("/bin/chmod", ["+a", "everyone deny delete", url.path]))?.status == 0
    }

    /// Stops this account's apps from reading the locked file, so it can't be copied.
    /// Padlock has to lift this before it can open the file, and puts it back after locking.
    @discardableResult
    public static func setCopyingBlocked(_ blocked: Bool, for file: URL) -> Bool {
        if !blocked, !isCopyingBlocked(file) { return true }
        _ = try? Shell.run("/bin/chmod", [blocked ? "+a" : "-a", "everyone deny list,search", file.path])
        return isCopyingBlocked(file) == blocked
    }

    public static func isCopyingBlocked(_ file: URL) -> Bool { access(file.path, R_OK | X_OK) != 0 }

    /// Where this folder is open right now, or nil if it's locked.
    public func openLocation() -> URL? {
        let wanted = url.resolvingSymlinksInPath().path
        return Self.allOpen().first { $0.file.path == wanted }?.mount
    }

    /// Every Padlock folder that's open on this Mac, including any opened before the app last quit.
    public static func allOpen() -> [(file: URL, mount: URL)] {
        guard let result = try? Shell.run("/usr/bin/hdiutil", ["info", "-plist"]), result.status == 0,
              let plist = try? PropertyListSerialization.propertyList(from: result.out, format: nil) as? [String: Any],
              let images = plist["images"] as? [[String: Any]] else { return [] }
        return images.compactMap { entry in
            guard let path = entry["image-path"] as? String else { return nil }
            let image = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            let file = image.deletingLastPathComponent()
            guard image.lastPathComponent == imageName, file.pathExtension == fileExtension,
                  let mount = mountPoint(entry) else { return nil }
            return (file, URL(fileURLWithPath: mount))
        }
    }

    /// Locks an open folder. Without `force`, refuses while a file in it is open.
    public static func close(_ mount: URL, force: Bool = false) throws {
        let result = try Shell.run("/usr/bin/hdiutil", ["detach", mount.path] + (force ? ["-force"] : []))
        if result.status == 0 || !isMounted(mount) { return }
        throw PadlockError.inUse(appsUsing(mount))
    }

    public static func isMounted(_ mount: URL) -> Bool {
        var info = statfs()
        guard statfs(mount.path, &info) == 0 else { return false }
        let root = withUnsafePointer(to: &info.f_mntonname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return root == mount.resolvingSymlinksInPath().path || root == mount.path
    }

    // MARK: Helpers

    @discardableResult
    private static func attach(_ image: URL, _ password: Data, _ options: [String]) throws -> String? {
        let result = try Shell.run("/usr/bin/hdiutil", ["attach", "-plist", "-stdinpass", "-owners", "on", "-noautoopen"] + options + [image.path],
                                   input: password)
        try check(result)
        let plist = try PropertyListSerialization.propertyList(from: result.out, format: nil) as? [String: Any]
        return plist.flatMap(mountPoint)
    }

    private static func mountPoint(_ plist: [String: Any]) -> String? {
        (plist["system-entities"] as? [[String: Any]])?.compactMap { $0["mount-point"] as? String }.first
    }

    /// Just after copying, macOS itself may hold the disk for a moment.
    private static func detachRetrying(_ path: String) throws {
        for attempt in 0..<10 {
            if try Shell.run("/usr/bin/hdiutil", ["detach", path]).status == 0 { return }
            Thread.sleep(forTimeInterval: 0.3 * Double(attempt + 1))
        }
        throw PadlockError.tool("macOS wouldn't close the new locked copy. Nothing was changed.")
    }

    private static func check(_ result: ToolResult) throws {
        guard result.status == 0 else {
            throw PadlockError.tool(result.err.isEmpty ? "macOS couldn't finish (code \(result.status))." : result.err)
        }
    }

    private static func appsUsing(_ mount: URL) -> [String] {
        guard let result = try? Shell.run("/usr/sbin/lsof", ["-F", "c", "--", mount.path]) else { return [] }
        let names = String(decoding: result.out, as: UTF8.self).split(separator: "\n").filter { $0.hasPrefix("c") }.map { String($0.dropFirst()) }
        return Array(Set(names)).sorted()
    }

    private static func volumeName(_ name: String) -> String {
        let clean = name.replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: "/", with: "-")
        let start = clean.hasPrefix("-") || clean.hasPrefix(".") ? "Folder " + clean : clean
        return String(start.prefix(60))
    }

    private static func freeName(for name: String, in parent: URL) -> URL {
        var candidate = parent.appendingPathComponent("\(name).\(fileExtension)")
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = parent.appendingPathComponent("\(name) \(number).\(fileExtension)")
            number += 1
        }
        return candidate
    }
}
