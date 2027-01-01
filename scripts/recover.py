#!/usr/bin/env python3
"""Open a .padlock folder without the Padlock app, using the recovery key.

Usage: python3 recover.py "/path/to/Taxes.padlock"

Uses only Python's standard library and macOS's hdiutil.
"""
import getpass, hashlib, hmac, json, os, subprocess, sys

ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"


def key_bytes(text):
    text = "".join(text.upper().replace("-", "").split()).translate(str.maketrans("OIL", "011"))
    if len(text) != 28 or any(c not in ALPHABET for c in text):
        sys.exit("That isn't a complete recovery key.")
    number = 0
    for c in text[:26]:
        number = number << 5 | ALPHABET.index(c)
    key = (number >> 2).to_bytes(16, "big")
    check = hashlib.sha256(b"padlock-checksum-v1" + key).digest()
    if text[26:] != ALPHABET[check[0] & 31] + ALPHABET[check[1] & 31]:
        sys.exit("That recovery key has a typo in it.")
    return key


def disk_password(key, folder_id):  # HKDF-SHA256
    prk = hmac.new(folder_id.encode(), key, hashlib.sha256).digest()
    return hmac.new(prk, b"padlock-disk-v1\x01", hashlib.sha256).hexdigest()


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    # Lifts Padlock's "Block copying" rule, if it's on. Harmless if it isn't.
    subprocess.run(["chmod", "-a", "everyone deny list,search", sys.argv[1]], stderr=subprocess.DEVNULL)
    with open(os.path.join(sys.argv[1], "info.json")) as f:
        info = json.load(f)
    key = key_bytes(getpass.getpass("Recovery key: ") if sys.stdin.isatty() else sys.stdin.readline())
    image = os.path.join(sys.argv[1], "contents.sparsebundle")
    sys.exit(subprocess.run(["hdiutil", "attach", "-stdinpass", image],
                            input=disk_password(key, info["id"]).encode()).returncode)
