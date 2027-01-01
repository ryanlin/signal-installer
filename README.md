# signal-installer

Installs [Signal Desktop](https://signal.org/download/linux/) on Fedora (and other non-Debian Linux distros) with an app-menu entry and icon.

Signal publishes no RPM, so this installs the official AppImage, after verifying its GPG signature against Signal's published key fingerprint.

## Usage

```bash
./install-signal.sh              # asks: current user or system-wide
./install-signal.sh --user       # ~/.local/...
./install-signal.sh --system     # /opt + /usr/local (uses sudo)
./install-signal.sh --uninstall --user   # or --system
```

Other options: `--appimage FILE` (use a local download; needs `FILE.gpg` beside it) and `--no-verify`.

## Notes

- x86_64 only (the only architecture Signal publishes an AppImage for).
- Works without FUSE 2 (not installed by default on Fedora) by falling back to extract-and-run.
- User installs auto-update via the AppImage. System installs are root-owned, so re-run the script to upgrade.
- Uninstall leaves your data in `~/.config/Signal`.
