import AppKit
import PadlockCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, ObservableObject {
    struct OpenFolder: Identifiable {
        let name: String
        let file: URL
        let mount: URL
        var id: URL { mount }
    }

    private static let idleLimit: TimeInterval = 10 * 60

    private let store = KeyStore()
    private let spares = KeyStore.defaultFile.deletingLastPathComponent().appendingPathComponent("Spare")
    /// Closes just-checked disks. Opening a folder waits for this.
    private let background = DispatchQueue(label: "padlock.closing", qos: .userInitiated)
    /// Prepares the next empty disk. Nothing waits for this.
    private let preparing = DispatchQueue(label: "padlock.preparing", qos: .utility)
    /// What's ticked in the menu. Before the first lock it's only a preference; after that, the saved key decides.
    var fingerprintOnly: Bool { store.fingerprintOnly ?? UserDefaults.standard.bool(forKey: "fingerprintOnly") }
    private var statusItem: NSStatusItem!
    private var window: NSWindow?
    @Published private(set) var openFolders: [OpenFolder] = [] { didSet { updateIcon(); updateStayAwake() } }
    @Published private(set) var busy = false
    @Published var iconPlace = IconPlace(rawValue: UserDefaults.standard.string(forKey: "iconPlace") ?? "") ?? .both {
        didSet {
            UserDefaults.standard.set(iconPlace.rawValue, forKey: "iconPlace")
            applyIconPlace()
        }
    }
    @Published private(set) var blockCopying = UserDefaults.standard.bool(forKey: "blockCopying")
    /// Locked files Padlock has seen, so switching Block copying on or off reaches all of them.
    private var knownFiles: [String] {
        get { UserDefaults.standard.stringArray(forKey: "knownFiles") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "knownFiles") }
    }
    var hasKey: Bool { store.exists }
    private var screenLock: ScreenLockWatcher?
    /// Held while a folder is open, so macOS doesn't slow down the auto-lock timer.
    private var stayAwake: NSObjectProtocol?
    private var poweringOff = false
    private var warnedThisTime = false
    private var timer: Timer?

    // MARK: Starting up

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateIcon()
        NSApp.mainMenu = mainMenu()
        applyIconPlace()
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()

        for found in LockedFolder.allOpen() { remember(found.file, found.mount) }
        applyCopyRule()

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(diskClosed), name: NSWorkspace.didUnmountNotification, object: nil)
        workspace.addObserver(self, selector: #selector(goingToSleep), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(goingToPowerOff), name: NSWorkspace.willPowerOffNotification, object: nil)
        screenLock = ScreenLockWatcher(
            onLock: { [weak self] in MainActor.assumeIsolated { _ = self?.closeAll(asking: false) } },
            onUnlock: { [weak self] in MainActor.assumeIsolated { self?.warnIfLeftOpen() } })
        let timer = Timer(timeInterval: 15, target: self, selector: #selector(checkAutoLock), userInfo: nil, repeats: true)
        // "Common" keeps it running while one of Padlock's own dialogs is open.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        // Opening a locked file or using the right-click menu also starts Padlock. No window for those.
        if notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool == true { showWindow() }
    }

    // MARK: Window, menu bar and Dock

    private func applyIconPlace() {
        statusItem.isVisible = iconPlace != .dock
        let windowWasOpen = window?.isVisible == true
        NSApp.setActivationPolicy(iconPlace == .menuBar ? .accessory : .regular)
        // macOS hides an app's windows when it leaves the Dock, so bring this one back.
        if windowWasOpen { DispatchQueue.main.async { self.showWindow() } }
    }

    @objc func showWindow() {
        if window == nil {
            let new = NSWindow(contentViewController: NSHostingController(rootView: MainView(app: self)))
            new.title = "Padlock"
            new.styleMask = [.titled, .closable, .miniaturizable]
            new.isReleasedWhenClosed = false
            new.center()
            new.setFrameAutosaveName("Main")
            window = new
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    @objc private func showAbout() {
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        let style: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                                                    .foregroundColor: NSColor.labelColor, .paragraphStyle: centered]
        let credits = NSMutableAttributedString(string: "Created by Sean Fleming\n", attributes: style)
        func link(_ title: String, _ address: String) {
            credits.append(NSAttributedString(string: title, attributes: style.merging([.link: URL(string: address)!]) { $1 }))
        }
        link("github.com/seanfleming2/padlock", "https://github.com/seanfleming2/padlock")
        credits.append(NSAttributedString(string: "\n", attributes: style))
        link("Donate with PayPal", "https://paypal.me/paysean1")
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    /// Clicking the Dock icon, or opening Padlock again from Applications.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow()
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        addOpenFolders(to: menu)
        menu.addItem(action("Lock a Folder…", #selector(chooseFolder)))
        return menu
    }

    private func mainMenu() -> NSMenu {
        let app = NSMenu()
        app.addItem(action("About Padlock", #selector(showAbout)))
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Padlock", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Padlock", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = NSMenu(title: "File")
        file.addItem(action("Lock a Folder…", #selector(chooseFolder), key: "n"))
        file.addItem(action("Lock All", #selector(lockAll), key: "l"))
        file.addItem(.separator())
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        // Without an Edit menu, Cmd+V wouldn't work in the recovery key box.
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let windows = NSMenu(title: "Window")
        windows.addItem(action("Padlock", #selector(showWindow), key: "0"))
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        let main = NSMenu()
        for menu in [app, file, edit, windows] {
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
        }
        return main
    }

    // MARK: From Finder

    func application(_ application: NSApplication, open urls: [URL]) {
        receive(urls)
    }

    /// Opens locked files and locks ordinary folders.
    func receive(_ urls: [URL]) {
        Task {
            for url in urls {
                if url.pathExtension == LockedFolder.fileExtension { await open(url) } else { await lock(url) }
            }
        }
    }

    @objc func lockFolder(_ board: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        // Let Finder finish its side before any window appears.
        Task { for url in urls { await lock(url) } }
    }

    // MARK: Locking a new folder

    private func lock(_ folder: URL) async {
        guard !busy else { return NSSound.beep() }
        busy = true
        defer { busy = false }
        let name = folder.lastPathComponent
        do {
            try LockedFolder.checkCanLock(folder)
            if try LockedFolder.isEmpty(folder), !Dialogs.confirmLockEmpty(name) { return }
            guard let key = try await keyForNewFolder(name) else { return }
            let panel = Dialogs.progress("Locking “\(name)” and checking the copy…")
            let result = await Task.detached { [spares] in Result { try LockedFolder.start(from: folder, key: key, spares: spares) } }.value
            panel.close()
            let (locked, snapshot, finish) = try result.get()
            know(locked.url)
            background.async { [blockCopying] in
                finish()
                if blockCopying { LockedFolder.setCopyingBlocked(true, for: locked.url) }
            }
            preparing.async { [spares] in LockedFolder.prepareSpare(in: spares, key: key) }
            if Dialogs.askTrashOriginal(name, file: locked.url.lastPathComponent) {
                try LockedFolder.trashOriginal(folder, ifStill: snapshot)
            }
            NSWorkspace.shared.activateFileViewerSelecting([locked.url])
        } catch {
            Dialogs.problem("“\(name)” wasn’t fully locked", error)
        }
    }

    private func keyForNewFolder(_ name: String) async throws -> MasterKey? {
        if store.exists {
            do { return try await store.load(reason: "lock “\(name)”").first }
            catch PadlockError.keysUnavailable {
                guard let typed = Dialogs.askRecoveryKey(for: name, .fingerprintsChanged) else { return nil }
                if let needed = store.mainKeyID, typed.id != needed { throw PadlockError.wrongRecoveryKey }
                try store.save([typed], fingerprintOnly: fingerprintOnly)
                return typed
            }
        }
        let key = MasterKey()
        guard Dialogs.showRecoveryKey(key, firstTime: true) else { return nil }
        try store.save([key], fingerprintOnly: fingerprintOnly)
        // Proves the saved key really opens with this fingerprint before anything depends on it.
        return try await store.load(reason: "lock “\(name)”").first
    }

    // MARK: Opening

    private func open(_ url: URL) async {
        guard !busy else { return NSSound.beep() }
        busy = true
        defer {
            busy = false
            // Cancelled or failed: it's still locked, so put the rule back.
            if blockCopying, !openFolders.contains(where: { $0.file.path == url.resolvingSymlinksInPath().path }) { LockedFolder.setCopyingBlocked(true, for: url) }
        }
        do {
            // If it was only just locked, let that finish first.
            await withCheckedContinuation { done in background.async { done.resume() } }
            LockedFolder.setCopyingBlocked(false, for: url)
            let locked = try LockedFolder(url: url)
            know(url)
            if let mount = locked.openLocation() {
                remember(url, mount)
                NSWorkspace.shared.open(mount)
                return
            }
            guard let key = try await key(for: locked) else { return }
            let mount = try await Task.detached { try locked.open(with: key) }.value
            remember(url, mount)
            NSWorkspace.shared.open(mount)
        } catch {
            Dialogs.problem("“\(url.deletingPathExtension().lastPathComponent)” couldn’t be opened", error)
        }
    }

    private func key(for locked: LockedFolder) async throws -> MasterKey? {
        var keys: [MasterKey] = []
        var reason = Dialogs.RecoveryReason.otherKey
        if store.exists {
            do { keys = try await store.load(reason: "open “\(locked.name)”") }
            catch PadlockError.keysUnavailable { reason = .fingerprintsChanged }
            catch PadlockError.fingerprintUnavailable { reason = .noTouchID }
        }
        if let key = keys.first(where: { $0.id == locked.keyID }) { return key }
        // Another Mac's folder, or this Mac was replaced: the recovery key gets it back.
        guard let typed = Dialogs.askRecoveryKey(for: locked.name, reason) else { return nil }
        guard typed.id == locked.keyID else { throw PadlockError.wrongRecoveryKey }
        // With the sensor out of action, open it just this once and leave the saved key alone.
        if reason != .noTouchID { try store.save(keys + [typed], fingerprintOnly: fingerprintOnly) }
        return typed
    }

    private func remember(_ file: URL, _ mount: URL) {
        guard !openFolders.contains(where: { $0.mount == mount }) else { return }
        openFolders.append(OpenFolder(name: file.deletingPathExtension().lastPathComponent, file: file.resolvingSymlinksInPath(), mount: mount))
    }

    private func know(_ file: URL) {
        if !knownFiles.contains(file.path) { knownFiles.append(file.path) }
    }

    // MARK: Block copying

    /// Open folders are left alone, because macOS has to read the file while it's open.
    private func applyCopyRule() {
        for path in knownFiles where FileManager.default.fileExists(atPath: path) {
            let file = URL(fileURLWithPath: path)
            if openFolders.contains(where: { $0.file.path == file.resolvingSymlinksInPath().path }) { continue }
            LockedFolder.setCopyingBlocked(blockCopying, for: file)
        }
    }

    func setBlockCopying(_ turnOn: Bool) {
        guard turnOn != blockCopying, !busy else { return }
        if turnOn, !Dialogs.confirmBlockCopying() { return objectWillChange.send() }
        blockCopying = turnOn
        UserDefaults.standard.set(turnOn, forKey: "blockCopying")
        applyCopyRule()
    }

    private func forget(_ closed: [OpenFolder]) {
        guard !closed.isEmpty else { return }
        openFolders.removeAll { folder in closed.contains { $0.mount == folder.mount } }
        if blockCopying { closed.forEach { LockedFolder.setCopyingBlocked(true, for: $0.file) } }
    }

    // MARK: Locking again

    @discardableResult
    func close(_ folder: OpenFolder, asking: Bool) -> Bool {
        var force = false
        while true {
            do {
                try LockedFolder.close(folder.mount, force: force)
                forget([folder])
                return true
            } catch {
                guard asking else { return false }
                switch Dialogs.stillInUse(folder.name, error) {
                case .tryAgain: force = false
                case .leaveOpen: return false
                case .lockAnyway: force = true
                }
            }
        }
    }

    @discardableResult
    private func closeAll(asking: Bool) -> Bool {
        openFolders.map { close($0, asking: asking) }.allSatisfy { $0 }
    }

    @objc private func diskClosed() { forget(openFolders.filter { !LockedFolder.isMounted($0.mount) }) }

    // MARK: Locking by itself

    @objc private func goingToSleep() { closeAll(asking: false) }
    @objc private func goingToPowerOff() { poweringOff = true }

    private func updateStayAwake() {
        if openFolders.isEmpty {
            stayAwake.map(ProcessInfo.processInfo.endActivity)
            stayAwake = nil
        } else if stayAwake == nil {
            stayAwake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Auto-locking open folders")
        }
    }

    @objc private func checkAutoLock() {
        guard !openFolders.isEmpty else { return }
        let screenLocked = ScreenLockWatcher.isLocked
        let anyInput = CGEventType(rawValue: ~0)!
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        guard screenLocked || idle >= Self.idleLimit else { warnedThisTime = false; return }
        if !closeAll(asking: false), !screenLocked { warnIfLeftOpen() }
    }

    /// Auto-lock never forces a folder shut, so say so when one had to stay open.
    private func warnIfLeftOpen() {
        guard !openFolders.isEmpty, !warnedThisTime, !busy else { return }
        warnedThisTime = true
        busy = true
        defer { busy = false }
        closeAll(asking: true)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard closeAll(asking: !poweringOff) || poweringOff else { return .terminateCancel }
        background.sync {}
        return .terminateNow
    }

    // MARK: Menu bar

    private func updateIcon() {
        let open = !openFolders.isEmpty
        statusItem?.button?.image = NSImage(systemSymbolName: open ? "lock.open.fill" : "lock.fill",
                                            accessibilityDescription: open ? "Padlock: folders are open" : "Padlock: everything is locked")
        NSApp.dockTile.badgeLabel = open ? "\(openFolders.count)" : nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        diskClosed()
        menu.removeAllItems()
        addOpenFolders(to: menu)
        menu.addItem(action("Lock a Folder…", #selector(chooseFolder)))
        menu.addItem(action("Open Padlock", #selector(showWindow)))
        menu.addItem(action("About Padlock", #selector(showAbout)))
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Padlock", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    private func addOpenFolders(to menu: NSMenu) {
        if openFolders.isEmpty {
            menu.addItem(withTitle: "Everything is locked", action: nil, keyEquivalent: "")
        } else {
            menu.addItem(.sectionHeader(title: "Open now"))
            for folder in openFolders {
                let item = NSMenuItem(title: folder.name, action: nil, keyEquivalent: "")
                item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
                let sub = NSMenu()
                sub.addItem(action("Lock", #selector(lockOne), folder.mount))
                sub.addItem(action("Show in Finder", #selector(showOne), folder.mount))
                item.submenu = sub
                menu.addItem(item)
            }
            menu.addItem(action("Lock All", #selector(lockAll)))
        }
        menu.addItem(.separator())
    }

    private func action(_ title: String, _ selector: Selector, _ object: Any? = nil, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self
        item.representedObject = object
        return item
    }

    @objc private func lockOne(_ item: NSMenuItem) {
        if let folder = openFolders.first(where: { $0.mount == item.representedObject as? URL }) { close(folder, asking: true) }
    }

    @objc private func showOne(_ item: NSMenuItem) {
        if let mount = item.representedObject as? URL { NSWorkspace.shared.open(mount) }
    }

    func show(_ folder: OpenFolder) { NSWorkspace.shared.open(folder.mount) }

    @objc func lockAll() { closeAll(asking: true) }

    @objc func chooseFolder() {
        if let folder = Dialogs.pickFolder() { Task { await lock(folder) } }
    }

    func setFingerprintOnly(_ turnOn: Bool) {
        guard turnOn != fingerprintOnly, !busy else { return }
        busy = true
        Task {
            // Also puts the switch back if this is cancelled.
            defer { busy = false }
            do {
                if turnOn {
                    guard KeyStore.canUseFingerprint else {
                        throw PadlockError.touchIDUnavailable("Touch ID isn't ready. Add a fingerprint in System Settings first.")
                    }
                    guard Dialogs.confirmFingerprintOnly() else { return }
                }
                if store.exists {
                    let keys = try await store.load(reason: turnOn ? "turn on Fingerprint only" : "turn off Fingerprint only")
                    try store.save(keys, fingerprintOnly: turnOn)
                }
                UserDefaults.standard.set(turnOn, forKey: "fingerprintOnly")
            } catch { Dialogs.problem("Fingerprint only wasn’t changed", error) }
        }
    }

    func showKey() {
        Task {
            do {
                if let key = try await store.load(reason: "show your recovery key").first { _ = Dialogs.showRecoveryKey(key, firstTime: false) }
            } catch { Dialogs.problem("Your recovery key couldn’t be shown", error) }
        }
    }
}
