import AppKit
import PadlockCore

/// Every window Padlock shows, built from standard Mac alerts and panels.
@MainActor
enum Dialogs {
    private static func alert(_ title: String, _ text: String, _ buttons: [String], style: NSAlert.Style = .informational) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.alertStyle = style
        buttons.forEach { alert.addButton(withTitle: $0) }
        return alert
    }

    private static func run(_ alert: NSAlert) -> Int {
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    static func problem(_ title: String, _ error: Error) {
        if error as? PadlockError == .cancelled { return }
        _ = run(alert(title, error.localizedDescription, ["OK"], style: .warning))
    }

    /// Shows the key with a Copy button. Returns true if the person says it's saved.
    static func showRecoveryKey(_ key: MasterKey, firstTime: Bool) -> Bool {
        let text = firstTime
            ? "This one key opens every folder you lock, if this Mac is ever lost, broken or erased. Save it in your password manager now.\n\nWithout it, those folders can't be recovered."
            : "This one key opens every folder you've locked. Keep it in your password manager, and don't share it."
        let alert = alert(firstTime ? "Save your recovery key" : "Your recovery key", text, firstTime ? ["I’ve Saved It", "Cancel"] : ["Done"])
        let view = RecoveryKeyView(key: key.recoveryKey)
        alert.accessoryView = view
        alert.layout()
        return run(alert) == 0
    }

    enum RecoveryReason { case otherKey, fingerprintsChanged, noTouchID }

    static func askRecoveryKey(for name: String, _ reason: RecoveryReason) -> MasterKey? {
        var message: String
        switch reason {
        case .otherKey: message = "“\(name)” was locked with a key this Mac doesn't have. Paste your recovery key."
        case .fingerprintsChanged: message = "Padlock can't unlock its saved key. This happens if your fingerprints changed while Fingerprint only is on, or if you moved to a new Mac. Paste your recovery key to set it up again."
        case .noTouchID: message = "Touch ID isn't available right now, and Fingerprint only is on. Paste your recovery key to open “\(name)” this time."
        }
        while true {
            let alert = alert("Enter your recovery key", message, ["Continue", "Cancel"])
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 330, height: 24))
            field.placeholderString = "XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX"
            field.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            field.setAccessibilityLabel("Recovery key")
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            guard run(alert) == 0 else { return nil }
            do { return try MasterKey(recoveryKey: field.stringValue) } catch { message = error.localizedDescription }
        }
    }

    static func confirmFingerprintOnly() -> Bool {
        run(alert("Use your fingerprint only?", "Your Mac login password will no longer open locked folders.\n\nYou'll need your recovery key if Touch ID stops working, or if you add or remove a fingerprint on this Mac. Make sure you have it saved.",
                  ["Turn On", "Cancel"])) == 0
    }

    static func confirmBlockCopying() -> Bool {
        run(alert("Block copying of locked folders?", "iCloud and some backup apps may skip your locked folders. If this Mac is lost or breaks, you could lose what's in them for good.\n\nThis doesn't make your files more secret. A copy already can't be opened without this Mac or your recovery key.\n\nIf you try to copy a locked folder, Finder will say an unexpected error occurred. That means the block is working.",
                  ["Block Copying", "Cancel"], style: .warning)) == 0
    }

    static func confirmLockEmpty(_ name: String) -> Bool {
        run(alert("“\(name)” is empty", "There are no files in this folder. Lock it anyway? You can add files after you open it.",
                  ["Lock Anyway", "Cancel"])) == 0
    }

    static func askTrashOriginal(_ name: String, file: String) -> Bool {
        run(alert("“\(name)” is locked", "“\(file)” is an exact, encrypted copy. The original folder is still there, unprotected.\n\nMove the original to the Trash? It stays readable until you empty the Trash.",
                  ["Move to Trash", "Keep Original"])) == 0
    }

    enum InUseChoice { case tryAgain, leaveOpen, lockAnyway }

    static func stillInUse(_ name: String, _ error: Error) -> InUseChoice {
        let alert = alert("“\(name)” is still unlocked", "\(error.localizedDescription) Save and close what you have open, then try again.\n\nLocking anyway could lose unsaved changes.",
                          ["Try Again", "Leave Open", "Lock Anyway"], style: .warning)
        alert.buttons[2].hasDestructiveAction = true
        return [.tryAgain, .leaveOpen, .lockAnyway][max(0, min(2, run(alert)))]
    }

    static func pickFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose a folder to lock with Touch ID."
        panel.prompt = "Lock"
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func progress(_ text: String) -> NSPanel {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        let label = NSTextField(labelWithString: text)
        label.lineBreakMode = .byTruncatingMiddle
        let stack = NSStackView(views: [spinner, label])
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 22, right: 22)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 64), styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "Padlock"
        panel.contentView = stack
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.center()
        panel.orderFrontRegardless()
        return panel
    }
}

private final class RecoveryKeyView: NSView {
    private let key: String
    private let button = NSButton(title: "Copy", target: nil, action: nil)

    init(key: String) {
        self.key = key
        super.init(frame: NSRect(x: 0, y: 0, width: 380, height: 32))
        let label = NSTextField(labelWithString: key)
        label.font = .monospacedSystemFont(ofSize: 12.5, weight: .medium)
        label.isSelectable = true
        label.setAccessibilityLabel("Recovery key")
        button.target = self
        button.action = #selector(copyKey)
        button.bezelStyle = .rounded
        let stack = NSStackView(views: [label, button])
        stack.frame = bounds
        stack.distribution = .equalSpacing
        stack.autoresizingMask = [.width, .height]
        addSubview(stack)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func copyKey() {
        let board = NSPasteboard.general
        board.clearContents()
        // Asks clipboard-history apps not to keep it, then clears it after two minutes.
        board.setString(key, forType: .string)
        board.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        let change = board.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) {
            if board.changeCount == change { board.clearContents() }
        }
        button.title = "Copied"
    }
}
