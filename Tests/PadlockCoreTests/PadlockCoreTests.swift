import XCTest
@testable import PadlockCore

final class PadlockCoreTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("padlock-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // Locked files refuse deletion, so lift that rule inside this test's own folder first.
        _ = try Shell.run("/bin/chmod", ["-R", "-P", "-N", dir.path])
        try FileManager.default.removeItem(at: dir)
    }

    private func dummyFolder(_ name: String = "Täxes & 'Stuff'") throws -> URL {
        let folder = dir.appendingPathComponent(name)
        let sub = folder.appendingPathComponent("Sub folder/deeper")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Empty"), withIntermediateDirectories: true)
        try Data("UNIQUE-SECRET-MARKER".utf8).write(to: folder.appendingPathComponent("note.txt"))
        try Data((0..<6_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: sub.appendingPathComponent("big.bin"))
        try Data().write(to: folder.appendingPathComponent(".hidden-empty"))
        try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("link").path, withDestinationPath: "note.txt")
        return folder
    }

    // MARK: Recovery key

    func testRecoveryKeyRoundTrip() throws {
        for _ in 0..<500 {
            let key = MasterKey()
            XCTAssertEqual(key.recoveryKey.count, 34)
            XCTAssertEqual(try MasterKey(recoveryKey: key.recoveryKey), key)
        }
    }

    func testRecoveryKeyForgivesFormatting() throws {
        let key = MasterKey()
        let messy = "  " + key.recoveryKey.lowercased().replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "0", with: "o").replacingOccurrences(of: "1", with: "l") + "\n"
        XCTAssertEqual(try MasterKey(recoveryKey: messy), key)
    }

    func testRecoveryKeyRejectsIncomplete() {
        XCTAssertThrowsError(try MasterKey(recoveryKey: ""))
        XCTAssertThrowsError(try MasterKey(recoveryKey: String(MasterKey().recoveryKey.dropLast())))
    }

    // MARK: Lock and open

    func testLockOpenEditAndLockAgain() throws {
        let folder = try dummyFolder(), key = MasterKey()
        let (locked, snapshot) = try LockedFolder.create(from: folder, key: key)
        XCTAssertEqual(locked.url.pathExtension, "padlock")
        XCTAssertNil(locked.openLocation())
        XCTAssertEqual(try FolderSnapshot(of: folder), snapshot, "original must be untouched")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".padlock-") }, [])

        let mount = try locked.open(with: key)
        addTeardownBlock { try? LockedFolder.close(mount, force: true) }
        XCTAssertEqual(locked.openLocation()?.path, mount.path)
        XCTAssertEqual(try locked.open(with: key).path, mount.path, "opening twice gives the same place")
        XCTAssertEqual(try String(contentsOf: mount.appendingPathComponent("note.txt"), encoding: .utf8), "UNIQUE-SECRET-MARKER")
        try Data("added later".utf8).write(to: mount.appendingPathComponent("new.txt"))
        try LockedFolder.close(mount)
        XCTAssertFalse(LockedFolder.isMounted(mount))
        XCTAssertNil(locked.openLocation())

        let again = try locked.open(with: key)
        XCTAssertEqual(try String(contentsOf: again.appendingPathComponent("new.txt"), encoding: .utf8), "added later")
        try LockedFolder.close(again)
    }

    func testContentsAndNamesAreNotReadableWhenLocked() throws {
        let (locked, _) = try LockedFolder.create(from: dummyFolder(), key: MasterKey())
        let walker = FileManager.default.enumerator(at: locked.url, includingPropertiesForKeys: [.isRegularFileKey])!
        var checked = 0
        for case let file as URL in walker where try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            let data = try Data(contentsOf: file)
            for secret in ["UNIQUE-SECRET-MARKER", "note.txt", "big.bin"] {
                XCTAssertNil(data.range(of: Data(secret.utf8)), "\(secret) is readable in \(file.lastPathComponent)")
            }
            checked += 1
        }
        XCTAssertGreaterThan(checked, 2)
    }

    func testWrongKeyCannotOpen() throws {
        let key = MasterKey()
        let (locked, _) = try LockedFolder.create(from: dummyFolder(), key: key)
        XCTAssertThrowsError(try locked.open(with: MasterKey())) { XCTAssertEqual($0 as? PadlockError, .wrongRecoveryKey) }
        // And the disk itself refuses, not just Padlock's own check.
        let image = locked.url.appendingPathComponent("contents.sparsebundle").path
        let result = try Shell.run("/usr/bin/hdiutil", ["attach", "-stdinpass", "-nobrowse", image], input: Data("wrong".utf8))
        XCTAssertNotEqual(result.status, 0)
    }

    func testOpenFileBlocksLocking() throws {
        let key = MasterKey()
        let (locked, _) = try LockedFolder.create(from: dummyFolder(), key: key)
        let mount = try locked.open(with: key)
        let handle = try FileHandle(forReadingFrom: mount.appendingPathComponent("note.txt"))
        XCTAssertThrowsError(try LockedFolder.close(mount)) {
            guard case .inUse(let apps)? = $0 as? PadlockError else { return XCTFail("\($0)") }
            XCTAssertFalse(apps.isEmpty)
        }
        XCTAssertTrue(LockedFolder.isMounted(mount))
        try handle.close()
        try LockedFolder.close(mount)
    }

    func testLockedFolderCannotBeDeletedMovedOrRenamed() throws {
        let key = MasterKey(), files = FileManager.default
        let (locked, _) = try LockedFolder.create(from: dummyFolder("Keep"), key: key)
        func assertProtected(_ when: String) {
            XCTAssertThrowsError(try files.trashItem(at: locked.url, resultingItemURL: nil), when)
            XCTAssertThrowsError(try files.moveItem(at: locked.url, to: dir.appendingPathComponent("Moved.padlock")), when)
            XCTAssertNotEqual(rmdir(locked.url.path), 0, when)
            XCTAssertTrue(files.fileExists(atPath: locked.url.path), when)
        }
        assertProtected("after locking")
        let mount = try locked.open(with: key)
        try Data("still saves".utf8).write(to: mount.appendingPathComponent("new.txt"))
        assertProtected("while open")
        try LockedFolder.close(mount)

        // Files made before this protection existed get it the next time they're opened.
        _ = try Shell.run("/bin/chmod", ["-N", locked.url.path])
        let again = try locked.open(with: key)
        XCTAssertEqual(try String(contentsOf: again.appendingPathComponent("new.txt"), encoding: .utf8), "still saves")
        try LockedFolder.close(again)
        assertProtected("after reopening")
    }

    func testBlockCopyingCanBeTurnedOnAndOff() throws {
        let key = MasterKey(), files = FileManager.default
        let (locked, _) = try LockedFolder.create(from: dummyFolder("Copy"), key: key)
        let copy = dir.appendingPathComponent("Copy of it.padlock")
        XCTAssertTrue(LockedFolder.setCopyingBlocked(true, for: locked.url))
        XCTAssertTrue(LockedFolder.setCopyingBlocked(true, for: locked.url), "twice is fine")
        XCTAssertThrowsError(try files.copyItem(at: locked.url, to: copy))
        XCTAssertNotEqual(try Shell.run("/bin/cp", ["-R", locked.url.path, copy.path]).status, 0)
        XCTAssertFalse(files.fileExists(atPath: copy.appendingPathComponent("info.json").path))
        XCTAssertThrowsError(try files.trashItem(at: locked.url, resultingItemURL: nil))

        XCTAssertTrue(LockedFolder.setCopyingBlocked(false, for: locked.url))
        XCTAssertThrowsError(try files.trashItem(at: locked.url, resultingItemURL: nil), "still protected from deletion")
        let mount = try LockedFolder(url: locked.url).open(with: key)
        XCTAssertTrue(files.fileExists(atPath: mount.appendingPathComponent("note.txt").path))
        try LockedFolder.close(mount)
    }

    func testPreparedDiskIsUsedOnceAndWorks() throws {
        let key = MasterKey(), files = FileManager.default, spares = dir.appendingPathComponent("Spare")
        func ready() throws -> [String] { try files.contentsOfDirectory(atPath: spares.path) }
        LockedFolder.prepareSpare(in: spares, key: key)
        LockedFolder.prepareSpare(in: spares, key: key)
        XCTAssertEqual(try ready().count, 1, "only ever one")

        let made = try LockedFolder.start(from: dummyFolder("Fast"), key: key, spares: spares)
        XCTAssertEqual(try ready(), [], "the prepared one was used")
        made.finish()
        let mount = try made.locked.open(with: key)
        XCTAssertEqual(mount.lastPathComponent, "Fast", "named after the folder")
        XCTAssertEqual(try String(contentsOf: mount.appendingPathComponent("note.txt"), encoding: .utf8), "UNIQUE-SECRET-MARKER")
        try LockedFolder.close(mount)
        XCTAssertThrowsError(try made.locked.open(with: MasterKey()))

        // With none ready, locking still works.
        let slow = try LockedFolder.start(from: dummyFolder("Slow"), key: key, spares: spares)
        slow.finish()
        XCTAssertNotEqual(slow.locked.info.id, made.locked.info.id)
    }

    func testBadPreparedDiskIsReplaced() throws {
        let key = MasterKey(), files = FileManager.default, spares = dir.appendingPathComponent("Spare")
        // Made for another key: cleared out, never used.
        LockedFolder.prepareSpare(in: spares, key: MasterKey())
        LockedFolder.prepareSpare(in: spares, key: key)
        let name = try XCTUnwrap(files.contentsOfDirectory(atPath: spares.path).first)
        XCTAssertTrue(name.hasPrefix(key.id))
        // Damaged: locking falls back to making a new one, and cleans up.
        try files.removeItem(at: spares.appendingPathComponent(name + "/contents.sparsebundle/token"))
        try files.removeItem(at: spares.appendingPathComponent(name + "/contents.sparsebundle/Info.plist"))
        let made = try LockedFolder.start(from: dummyFolder("Repaired"), key: key, spares: spares)
        made.finish()
        try LockedFolder.close(made.locked.open(with: key))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".padlock-") }, [])
    }

    func testTimeToLockWithPreparedDisk() throws {
        let key = MasterKey(), spares = dir.appendingPathComponent("Spare"), folder = try dummyFolder("Timed")
        for ready in [false, true] {
            if ready { LockedFolder.prepareSpare(in: spares, key: key) }
            let start = Date()
            let made = try LockedFolder.start(from: folder, key: key, spares: spares)
            print("TIMING prepared=\(ready): \(String(format: "%.2f", Date().timeIntervalSince(start)))s")
            made.finish()
        }
    }

    func testSecondLockDoesNotReplaceFirst() throws {
        let folder = try dummyFolder("Same"), key = MasterKey()
        let one = try LockedFolder.create(from: folder, key: key).locked
        let two = try LockedFolder.create(from: folder, key: key).locked
        XCTAssertEqual(one.url.lastPathComponent, "Same.padlock")
        XCTAssertEqual(two.url.lastPathComponent, "Same 2.padlock")
    }

    func testVerifyCatchesDifferences() throws {
        let folder = try dummyFolder("A"), copy = dir.appendingPathComponent("B")
        try FileManager.default.copyItem(at: folder, to: copy)
        let snapshot = try FolderSnapshot(of: folder)
        XCTAssertNoThrow(try FolderSnapshot.verify(original: folder, snapshot: snapshot, copy: copy))
        try Data("UNIQUE-SECRET-MARKEX".utf8).write(to: copy.appendingPathComponent("note.txt"))
        XCTAssertThrowsError(try FolderSnapshot.verify(original: folder, snapshot: snapshot, copy: copy))
    }

    func testChangedOriginalIsNotTrashed() throws {
        let folder = try dummyFolder("Changing")
        let snapshot = try FolderSnapshot(of: folder)
        try Data("new work".utf8).write(to: folder.appendingPathComponent("late.txt"))
        XCTAssertThrowsError(try LockedFolder.trashOriginal(folder, ifStill: snapshot)) { XCTAssertEqual($0 as? PadlockError, .originalChanged) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    func testNoticesEmptyFolders() throws {
        let folder = dir.appendingPathComponent("Nothing")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertTrue(try LockedFolder.isEmpty(folder))
        try Data("x".utf8).write(to: folder.appendingPathComponent(".DS_Store"))
        XCTAssertTrue(try LockedFolder.isEmpty(folder))
        try Data().write(to: folder.appendingPathComponent(".hidden"))
        XCTAssertFalse(try LockedFolder.isEmpty(folder), "other hidden files count")
        XCTAssertThrowsError(try LockedFolder.isEmpty(dir.appendingPathComponent("missing")))
    }

    func testRefusesImportantFolders() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        for path in [home.path, "/Users", "/Applications", "/System/Library", home.path + "/Library", home.path + "/Downloads"] {
            XCTAssertThrowsError(try LockedFolder.checkCanLock(URL(fileURLWithPath: path)), path)
        }
        XCTAssertNoThrow(try LockedFolder.checkCanLock(dummyFolder("Fine")))
    }

    // MARK: Opening without the app

    func testRecoveryScriptOpensFolder() throws {
        let key = MasterKey()
        let (locked, _) = try LockedFolder.create(from: dummyFolder("Script"), key: key)
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/recover.py")
        XCTAssertTrue(LockedFolder.setCopyingBlocked(true, for: locked.url), "the script must cope with Block copying")
        let result = try Shell.run("/usr/bin/python3", [script.path, locked.url.path], input: Data((key.recoveryKey + "\n").utf8))
        XCTAssertEqual(result.status, 0, result.err)
        let mount = try XCTUnwrap(locked.openLocation())
        XCTAssertTrue(FileManager.default.fileExists(atPath: mount.appendingPathComponent("note.txt").path))
        try LockedFolder.close(mount)
    }

    // MARK: Auto-lock

    /// Padlock is in the background when the screen locks, and macOS holds messages back from background apps.
    func testScreenLockIsNoticedInTheBackground() {
        let center = DistributedNotificationCenter.default()
        let locked = expectation(description: "lock noticed"), unlocked = expectation(description: "unlock noticed")
        let id = UUID().uuidString
        let watcher = ScreenLockWatcher(lockName: "padlock.lock.\(id)", unlockName: "padlock.unlock.\(id)",
                                        onLock: { locked.fulfill() }, onUnlock: { unlocked.fulfill() })
        center.suspended = true
        defer { center.suspended = false }
        center.post(name: .init("padlock.lock.\(id)"), object: nil)
        center.post(name: .init("padlock.unlock.\(id)"), object: nil)
        wait(for: [locked, unlocked], timeout: 5)
        withExtendedLifetime(watcher) {}
    }

    // MARK: Key storage on the security chip

    func testKeyStoreRoundTrip() async throws {
        let file = dir.appendingPathComponent("store/keys.json")
        let store = KeyStore(file: file, requiresTouch: false)
        let keys = [MasterKey(), MasterKey()]
        XCTAssertFalse(store.exists)
        try store.save(keys, fingerprintOnly: false)
        XCTAssertEqual(store.mainKeyID, keys[0].id)
        let loaded = try await store.load(reason: "test")
        XCTAssertEqual(loaded, keys)
        let raw = try Data(contentsOf: file)
        XCTAssertNil(raw.range(of: Data(keys[0].bytes.base64EncodedString().utf8)))
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testTurningOnFingerprintOnlyLeavesNoPasswordCopy() async throws {
        let file = dir.appendingPathComponent("keys.json"), old = file.appendingPathExtension("previous")
        let store = KeyStore(file: file, requiresTouch: false), key = MasterKey()
        XCTAssertNil(store.fingerprintOnly)
        try store.save([key], fingerprintOnly: false)
        try store.save([key], fingerprintOnly: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path))
        try store.save([key], fingerprintOnly: true)
        XCTAssertEqual(store.fingerprintOnly, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        let loaded = try await store.load(reason: "test")
        XCTAssertEqual(loaded, [key])
    }

    /// Creating a key never prompts, so this can use the real Touch ID rules.
    func testRealTouchIDKeysCanBeCreated() throws {
        try XCTSkipUnless(KeyStore.canUseFingerprint, "needs Touch ID")
        for only in [false, true] {
            let store = KeyStore(file: dir.appendingPathComponent("real-\(only).json"))
            try store.save([MasterKey()], fingerprintOnly: only)
            XCTAssertEqual(store.fingerprintOnly, only)
        }
    }

    func testDamagedKeyStoreAsksForRecovery() async throws {
        let file = dir.appendingPathComponent("keys.json")
        try Data("{}".utf8).write(to: file)
        do {
            _ = try await KeyStore(file: file, requiresTouch: false).load(reason: "test")
            XCTFail("should fail")
        } catch { XCTAssertEqual(error as? PadlockError, .keysUnavailable) }
    }
}
