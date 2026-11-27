#!/bin/sh
# Installs a pi-overlay-native release tarball into pi's extension directory.
#
#   tar xzf pi-overlay-native-<version>-macos-universal.tar.gz
#   cd pi-overlay-native-<version>-macos-universal && ./install.sh
#
# Expected next to this script: pi-overlay-native, markdown-it.min.js,
# extension.ts and, optionally, PiOverlayNotifier.app.
#
# Afterwards restart pi (or /reload) and run /overlay in the terminal you want
# to type into. /overlay again stops it.
set -eu

SRC=$(cd "$(dirname "$0")" && pwd)
DEST=${PI_OVERLAY_EXT_DIR:-$HOME/.pi/agent/extensions/tty-overlay}

if [ "$(uname -s)" != "Darwin" ]; then
    echo "install.sh: macOS only" >&2
    exit 1
fi

for file in pi-overlay-native markdown-it.min.js extension.ts; do
    if [ ! -f "$SRC/$file" ]; then
        echo "install.sh: missing $file next to this script" >&2
        exit 1
    fi
done

mkdir -p "$DEST"

# Older installs kept a copy under the legacy binary name. It shadows nothing
# once pi-overlay-native is present, but a stale one is what makes a tty overlay
# come up without newer controls, so remove them.
rm -f "$DEST/tty_overlay_native" "$DEST/pi-overlay" "$DEST/pi-oui"

install -m 755 "$SRC/pi-overlay-native" "$DEST/pi-overlay-native"
install -m 644 "$SRC/markdown-it.min.js" "$DEST/markdown-it.min.js"
install -m 644 "$SRC/extension.ts" "$DEST/index.ts"

# A browser-downloaded tarball is quarantined. pi spawns this binary itself, so
# there is no window in which a Gatekeeper prompt could be answered: drop the
# flag here instead.
xattr -d com.apple.quarantine "$DEST/pi-overlay-native" 2>/dev/null || true

if [ -d "$SRC/PiOverlayNotifier.app" ]; then
    mkdir -p "$HOME/Applications"
    rm -rf "$HOME/Applications/PiOverlayNotifier.app"
    cp -R "$SRC/PiOverlayNotifier.app" "$HOME/Applications/"
    xattr -dr com.apple.quarantine "$HOME/Applications/PiOverlayNotifier.app" 2>/dev/null || true
    LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
    [ -x "$LSREGISTER" ] && "$LSREGISTER" -f "$HOME/Applications/PiOverlayNotifier.app" >/dev/null 2>&1 || true
    echo "notifications: installed ~/Applications/PiOverlayNotifier.app"
else
    echo "notifications: skipped (no PiOverlayNotifier.app in this tarball)"
fi

echo "installed into $DEST"
echo "next: restart pi (or /reload), then run /overlay"
