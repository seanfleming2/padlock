# Padlock

A small, native Mac app that locks folders with Touch ID, right from Finder.

> **Early version.** It hasn't had an independent security review. Keep another copy of anything you can't afford to lose.

- **Lock:** right-click a folder and choose **Lock with Touch ID** (it may be under Services). You get one encrypted `.padlock` file next to the original, and Padlock then offers to move the original to the Trash.
- **Open:** double-click the locked file and use your fingerprint. It opens in Finder like a disk.
- **Lock again:** eject it, or use the padlock in the menu bar. Padlock also locks open folders when the Mac sleeps, when the screen locks, or after 10 idle minutes, unless a file is still in use.

Padlock has one small window where you can drop folders and change settings. Choose whether its icon shows in the menu bar, the Dock or both.

There's no account, and Padlock makes no network connections.

## Install

You need macOS 14 or later, a Mac with Touch ID, and Xcode. There's no ready-made download yet, so you build it yourself:

```bash
git clone https://github.com/seanfleming2/padlock.git
cd padlock
scripts/build.sh
cp -R build/Padlock.app /Applications/
open /Applications/Padlock.app
```

## Your recovery key

The first time you lock a folder, Padlock shows one recovery key. It opens every folder you lock, so save it in a password manager.

**If you lose both the Mac and the recovery key, your locked files are gone.** Nobody can recover them.

If the app itself ever stops working, this opens a locked folder using only the recovery key and tools that come with macOS and Xcode:

```bash
python3 scripts/recover.py "/path/to/Folder.padlock"
```

## Fingerprint only

By default your Mac login password works in place of a fingerprint. To stop that, turn on **Fingerprint only** in Padlock's window, ideally before you lock your first folder. You'll then need your recovery key if Touch ID stops working or if you add or remove a fingerprint.

If you turn it on later, backups made earlier may still hold a copy of the saved key that your login password can open on this Mac.

## How it works

- Each locked folder is a standard macOS encrypted disk image (AES-256), with its own password derived from your recovery key.
- The key is stored on your Mac sealed by the Secure Enclave, which needs your fingerprint (or your Mac login password, unless Fingerprint only is on) to unseal it.
- Before offering to trash the original, Padlock reopens the locked copy and compares every file with it.

## Deleting a locked folder

macOS refuses to trash, move or rename a `.padlock` file unless an administrator approves, so you can't lose one by accident. To remove the rule from one file:

```bash
chmod -N "/path/to/Folder.padlock"
```

This doesn't work on disks without Mac permissions, such as exFAT USB drives.

## Block copying

Off by default. When it's on, other apps can't read locked files, so they can't be copied while locked. **iCloud and some backup apps may skip them too, so you could lose those files if the Mac is lost or breaks.** It doesn't make your files more secret: a copy already can't be opened without this Mac or your recovery key.

When a copy is blocked, Finder says "The operation can't be completed because an unexpected error occurred (error code 0)", and may show the file's size as zero bytes. Nothing is broken: that's the block working. Apps can't change Finder's wording.

## What it doesn't protect against

- Deliberate deletion by someone with an administrator password or Terminal access to your account. Keep a backup.
- Anyone using your Mac while a folder is open.
- Someone who knows your Mac login password, unless you turn on **Fingerprint only**.
- Copies made before you locked the folder, such as in backups, iCloud or the Trash.
- The locked file's own name and approximate size, which stay visible.

## Tests

```bash
swift test --parallel
```

## Created by

[Sean Fleming](https://github.com/seanfleming2)

Padlock is free. If it's useful to you, you can [donate with PayPal](https://paypal.me/paysean1).

## License

[MIT](LICENSE)
