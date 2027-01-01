#!/usr/bin/env bash
# Signal Desktop installer for Fedora (and other non-Debian Linux distros).
#
# Signal publishes no RPM; the official cross-distro build is an AppImage
# (https://signal.org/download/linux/). This script downloads it, verifies
# Signal's GPG signature, extracts the app icons, and registers a launcher
# so Signal shows up in the application menu like any other app.
#
# Usage:
#   ./install-signal.sh [--user | --system] [--uninstall] [--appimage FILE]
#
#   --user       install for the current user only (default when not root)
#   --system     install for all users (needs root; will use sudo)
#   --uninstall  remove a previous install of the chosen scope
#   --appimage   use a local AppImage instead of downloading (a FILE.gpg next
#                to it is still required unless --no-verify is given)
#   --no-verify  skip signature verification (not recommended)
#   -h, --help   show this help
#
# With no scope option and a terminal attached, you are asked which to use.

set -euo pipefail

APPIMAGE_URL="https://updates.signal.org/desktop/signal-desktop.AppImage"
SIG_URL="https://updates.signal.org/desktop/signal-desktop.AppImage.gpg"
KEY_URL="https://updates.signal.org/static/desktop/appimage.asc"
KEY_FPR="4B16B7232DFAA439AD791002EF9F501F13EED94C"   # from signal.org/download/linux

SCOPE=""
UNINSTALL=0
VERIFY=1
LOCAL_APPIMAGE=""

die()  { echo "error: $*" >&2; exit 1; }
info() { echo "==> $*"; }

usage() { sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; }

while [[ $# -gt 0 ]]; do
    case "$1" in
        --user)      SCOPE=user ;;
        --system)    SCOPE=system ;;
        --uninstall) UNINSTALL=1 ;;
        --no-verify) VERIFY=0 ;;
        --appimage)  [[ $# -ge 2 ]] || die "--appimage needs a file"; LOCAL_APPIMAGE="$2"; shift ;;
        -h|--help)   usage; exit 0 ;;
        *) die "unknown option: $1 (try --help)" ;;
    esac
    shift
done

# ---- choose scope ---------------------------------------------------------
if [[ -z "$SCOPE" ]]; then
    if [[ $EUID -eq 0 ]]; then
        SCOPE=system
    elif [[ -t 0 ]]; then
        echo "Install Signal for:"
        echo "  1) the current user only ($USER)"
        echo "  2) all users (system-wide, needs sudo)"
        read -rp "Choose [1/2]: " choice
        case "$choice" in 1) SCOPE=user ;; 2) SCOPE=system ;; *) die "invalid choice" ;; esac
    else
        SCOPE=user
    fi
fi

if [[ "$SCOPE" == system ]]; then
    PREFIX=/usr/local
    OPT_DIR=/opt/signal-desktop
    SHARE=$PREFIX/share
    SUDO=""
    [[ $EUID -eq 0 ]] || SUDO="sudo"
else
    [[ $EUID -ne 0 ]] || die "--user as root would install into root's home; use --system or run as a normal user"
    PREFIX="$HOME/.local"
    OPT_DIR="$HOME/.local/opt/signal-desktop"
    SHARE="${XDG_DATA_HOME:-$HOME/.local/share}"
    SUDO=""
fi
BIN_DIR=$PREFIX/bin
APPS_DIR=$SHARE/applications
ICON_ROOT=$SHARE/icons/hicolor
WRAPPER=$BIN_DIR/signal-desktop
DESKTOP_FILE=$APPS_DIR/signal-desktop.desktop

refresh_caches() {
    $SUDO update-desktop-database "$APPS_DIR" >/dev/null 2>&1 || true
    $SUDO gtk-update-icon-cache -q -t -f "$ICON_ROOT" >/dev/null 2>&1 || true
}

# ---- uninstall ------------------------------------------------------------
if [[ $UNINSTALL -eq 1 ]]; then
    info "Removing Signal ($SCOPE install)"
    $SUDO rm -rf "$OPT_DIR"
    $SUDO rm -f "$WRAPPER" "$DESKTOP_FILE"
    $SUDO find "$ICON_ROOT" -name 'signal-desktop.png' -delete 2>/dev/null || true
    refresh_caches
    echo "Removed. Your Signal data (~/.config/Signal) was left untouched."
    exit 0
fi

# ---- prerequisites --------------------------------------------------------
[[ "$(uname -m)" == x86_64 ]] || die "Signal's AppImage is only published for x86_64 (this is $(uname -m))"
for c in curl gpg install; do command -v "$c" >/dev/null || die "missing required tool: $c (sudo dnf install $c)"; done
[[ "$SCOPE" == system && -n "$SUDO" ]] && { command -v sudo >/dev/null || die "sudo not found; run as root"; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/dl" "$WORK/gnupg" "$WORK/extract"
chmod 700 "$WORK/gnupg"

# ---- obtain + verify ------------------------------------------------------
if [[ -n "$LOCAL_APPIMAGE" ]]; then
    [[ -f "$LOCAL_APPIMAGE" ]] || die "no such file: $LOCAL_APPIMAGE"
    cp "$LOCAL_APPIMAGE" "$WORK/dl/signal-desktop.AppImage"
    [[ -f "$LOCAL_APPIMAGE.gpg" ]] && cp "$LOCAL_APPIMAGE.gpg" "$WORK/dl/signal-desktop.AppImage.gpg"
else
    info "Downloading Signal AppImage (this is ~150 MB)"
    curl -fL --progress-bar -o "$WORK/dl/signal-desktop.AppImage" "$APPIMAGE_URL"
    curl -fsSL -o "$WORK/dl/signal-desktop.AppImage.gpg" "$SIG_URL"
fi

if [[ $VERIFY -eq 1 ]]; then
    [[ -f "$WORK/dl/signal-desktop.AppImage.gpg" ]] || die "no signature file found; provide FILE.gpg or pass --no-verify"
    info "Verifying signature"
    curl -fsSL -o "$WORK/dl/appimage.asc" "$KEY_URL"
    export GNUPGHOME="$WORK/gnupg"          # throwaway keyring, user's is untouched
    gpg --batch --quiet --import "$WORK/dl/appimage.asc"
    gpg --batch --with-colons --fingerprint 2>/dev/null | awk -F: '$1=="fpr"{print $10}' | grep -qx "$KEY_FPR" \
        || die "downloaded signing key does not match expected fingerprint $KEY_FPR"
    status=$(gpg --batch --status-fd 1 --verify "$WORK/dl/signal-desktop.AppImage.gpg" "$WORK/dl/signal-desktop.AppImage" 2>/dev/null || true)
    grep -q "^\[GNUPG:\] VALIDSIG $KEY_FPR" <<<"$status" \
        || die "signature verification FAILED; refusing to install"
    echo "    good signature from Signal Messenger, LLC ($KEY_FPR)"
    unset GNUPGHOME
else
    echo "    WARNING: signature verification skipped"
fi

# ---- extract icons --------------------------------------------------------
info "Extracting icons"
chmod +x "$WORK/dl/signal-desktop.AppImage"
# --appimage-extract works without FUSE; it unpacks into the cwd.
( cd "$WORK/extract" && "$WORK/dl/signal-desktop.AppImage" --appimage-extract >/dev/null 2>&1 ) \
    || die "could not extract the AppImage"
ROOT="$WORK/extract/squashfs-root"

ICON_STAGE="$WORK/icons"
mkdir -p "$ICON_STAGE"
found=0
while IFS= read -r -d '' f; do
    size=$(basename "$(dirname "$(dirname "$f")")")        # e.g. 256x256
    [[ "$size" =~ ^[0-9]+x[0-9]+$ ]] || continue
    mkdir -p "$ICON_STAGE/$size/apps"
    cp "$f" "$ICON_STAGE/$size/apps/signal-desktop.png"
    found=1
done < <(find "$ROOT/usr/share/icons" -path '*/apps/*.png' -print0 2>/dev/null)
if [[ $found -eq 0 ]]; then
    # fallback: top-level icon shipped in the AppImage root
    fallback=$(find "$ROOT" -maxdepth 1 -name '*.png' | head -n1)
    [[ -z "$fallback" && -e "$ROOT/.DirIcon" ]] && fallback="$ROOT/.DirIcon"
    [[ -n "$fallback" ]] || die "no icon found inside the AppImage"
    mkdir -p "$ICON_STAGE/512x512/apps"
    cp -L "$fallback" "$ICON_STAGE/512x512/apps/signal-desktop.png"
fi

# ---- install --------------------------------------------------------------
info "Installing to $OPT_DIR ($SCOPE)"
$SUDO install -d -m 755 "$OPT_DIR" "$BIN_DIR" "$APPS_DIR"
$SUDO install -m 755 "$WORK/dl/signal-desktop.AppImage" "$OPT_DIR/signal-desktop.AppImage"

(cd "$ICON_STAGE" && find . -name '*.png' -print0) | while IFS= read -r -d '' rel; do
    $SUDO install -D -m 644 "$ICON_STAGE/$rel" "$ICON_ROOT/$rel"
done

# Wrapper: falls back to extract-and-run when FUSE 2 isn't installed (Fedora default).
cat >"$WORK/signal-desktop" <<EOF
#!/usr/bin/env bash
APP="$OPT_DIR/signal-desktop.AppImage"
if [[ -z "\${APPIMAGE_EXTRACT_AND_RUN:-}" ]] && ! { [[ -e /dev/fuse ]] && command -v fusermount >/dev/null 2>&1 && ldconfig -p 2>/dev/null | grep -q 'libfuse\.so\.2'; }; then
    export APPIMAGE_EXTRACT_AND_RUN=1
fi
exec "\$APP" "\$@"
EOF
$SUDO install -m 755 "$WORK/signal-desktop" "$WRAPPER"

cat >"$WORK/signal-desktop.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Signal
GenericName=Private Messenger
Comment=Send and receive messages privately with Signal
Exec=$WRAPPER %U
Icon=signal-desktop
Terminal=false
Categories=Network;InstantMessaging;Chat;
StartupWMClass=signal
MimeType=x-scheme-handler/sgnl;x-scheme-handler/signalcaptcha;
Keywords=signal;messenger;chat;
EOF
$SUDO install -m 644 "$WORK/signal-desktop.desktop" "$DESKTOP_FILE"
refresh_caches

echo
echo "Signal installed ($SCOPE)."
echo "  Launch it from the application menu, or run: signal-desktop"
[[ "$SCOPE" == user && ":$PATH:" != *":$BIN_DIR:"* ]] && echo "  Note: $BIN_DIR is not in your PATH; the menu entry works regardless."
[[ "$SCOPE" == system ]] && echo "  Note: the system copy is root-owned so Signal can't self-update; re-run this script to upgrade."
exit 0
