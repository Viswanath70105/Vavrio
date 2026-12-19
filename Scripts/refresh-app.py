"""Verify by default. Refresh only after the user manually quits Vavrio."""
import argparse
import ctypes
import hashlib
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile


def verify(bundle):
    if bundle.is_symlink() or not bundle.is_dir():
        raise SystemExit("Expected a real app directory")
    files = {}
    for path in bundle.rglob("*"):
        if path.is_symlink() or not (path.is_file() or path.is_dir()):
            raise SystemExit("Unexpected bundle entry")
        if path.is_file():
            files[path.relative_to(bundle)] = hashlib.sha256(path.read_bytes()).digest()
    info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
    if (info["CFBundleIdentifier"] != "io.github.viswanath70105.Vavrio"
            or info["CFBundleExecutable"] != "Vavrio"):
        raise SystemExit("Wrong app identity")
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", bundle], check=True)
    print(bundle, info["CFBundleVersion"], info.get("VavrioCommit", "unversioned"))
    return files


def check_quit():
    if subprocess.run(["/usr/bin/pgrep", "-x", "Vavrio"], stdout=subprocess.DEVNULL).returncode != 1:
        raise SystemExit("Cannot confirm Vavrio is closed")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("package", type=Path)
    parser.add_argument("--install-after-confirmed-quit", action="store_true")
    args = parser.parse_args()
    installed = Path("/Applications/Vavrio.app")
    build = Path(__file__).resolve().parents[1] / ".build"
    if args.package.resolve().parent.parent != build / "app-packages":
        raise SystemExit("Expected a locally packaged Vavrio app")
    new, old = verify(args.package), verify(installed)
    if not args.install_after_confirmed_quit or new == old:
        return
    check_quit()
    root = build / "app-backups"
    root.mkdir(exist_ok=True)
    if root.resolve() != root or root.stat().st_dev != installed.stat().st_dev:
        raise SystemExit("Need a local backup folder on the same volume")
    backup = Path(tempfile.mkdtemp(prefix="before-", dir=root)) / "Vavrio.app"
    subprocess.run(["/usr/bin/ditto", args.package, backup], check=True)
    if verify(backup) != new or verify(installed) != old:
        raise SystemExit("App changed during staging")
    swap = ctypes.CDLL(None, use_errno=True).renamex_np
    swap.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    check_quit()
    if swap(os.fsencode(backup), os.fsencode(installed), 2):  # RENAME_SWAP
        raise OSError(ctypes.get_errno(), "App exchange failed")
    print("Original saved at", backup)
    if verify(backup) != old or verify(installed) != new:
        raise SystemExit("Post-install verification failed. Preserve both copies.")


if __name__ == "__main__":
    main()
