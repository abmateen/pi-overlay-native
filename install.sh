#!/bin/sh
# Installs PiOverlay.app and/or pi's extension, or bootstraps them from a
# GitHub release.
#
#   # from an unpacked release tarball
#   ./install.sh
#
#   # one-liner: latest release, checksum-verified, app + extension installed
#   curl -fsSL https://raw.githubusercontent.com/abmateen/pi-overlay-native/main/install.sh | sh
#
#   # pinned to a tag (recommended for scripts)
#   curl -fsSL https://raw.githubusercontent.com/abmateen/pi-overlay-native/v1.2.0/install.sh \
#     | sh -s -- --version 1.2.0
#
#   # the app is already in Applications: only wire up pi's extension
#   ./install.sh --install-extension
#
#   # remove both again
#   ./install.sh --uninstall
#
# The app goes into /Applications when the user can write there, otherwise into
# ~/Applications. The extension is a symlink in pi's extension directory that
# points at the app's Resources/extension.ts, so app updates move the extension
# with it and the extension directory holds no binary.
#
# The script is dual-mode: run from a directory that holds the app it installs
# that copy; run through a pipe it downloads the release tarball, checks it
# against the release's SHA256SUMS, and installs the extracted app.
set -eu

REPO=${PI_OVERLAY_REPO:-abmateen/pi-overlay-native}
BIN=pi-overlay-native
APP=PiOverlay.app
NOTIFIER=PiOverlayNotifier.app
LEGACY="pi-oui pi-overlay tty_overlay_native"
DEFAULT_DEST=$HOME/.pi/agent/extensions/tty-overlay
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

VERSION=${PI_OVERLAY_VERSION:-}
DEST=${PI_OVERLAY_EXT_DIR:-$DEFAULT_DEST}
APPS_DIR=${PI_OVERLAY_APPS_DIR:-}
UNINSTALL=0
DRY_RUN=0
NO_NOTIFIER=${PI_OVERLAY_NO_NOTIFIER:-0}
KEEP_NOTIFIER=0
EXTENSION_ONLY=0

usage() {
    cat <<'EOF'
usage: install.sh [options]

  --version X.Y.Z     release to download (default: latest; env PI_OVERLAY_VERSION)
  --install-extension only install pi's extension, using an app that is
                      already in Applications
  --apps-dir PATH     where PiOverlay.app goes (default /Applications when
                      writable, else ~/Applications; env PI_OVERLAY_APPS_DIR)
  --dir PATH          pi extension directory
                      (default ~/.pi/agent/extensions/tty-overlay;
                      env PI_OVERLAY_EXT_DIR)
  --no-notifier       remove the notification helper from the installed app
  --keep-notifier     with --uninstall: leave ~/Applications/PiOverlayNotifier.app
  --uninstall         remove the app, the extension files and the legacy helper
  --dry-run           print what would happen, change nothing
  -h, --help          this text

When the script is piped in (curl ... | sh) it downloads the release tarball
and verifies its SHA256 against the release's SHA256SUMS before installing.
Set PI_OVERLAY_ASSET_BASE to use a mirror instead of GitHub Releases.
EOF
}

die() { printf '%s\n' "install.sh: $*" >&2; exit 1; }
say() { printf '%s\n' "$*"; }

run() {
    if [ "$DRY_RUN" -eq 1 ]; then
        say "would: $*"
        return 0
    fi
    "$@"
}

while [ $# -gt 0 ]; do
    case $1 in
        --version|--dir|--apps-dir)
            [ $# -ge 2 ] || die "$1 needs a value"
            case $1 in
                --version) VERSION=$2 ;;
                --dir) DEST=$2 ;;
                --apps-dir) APPS_DIR=$2 ;;
            esac
            shift 2
            ;;
        --version=*) VERSION=${1#*=}; shift ;;
        --dir=*) DEST=${1#*=}; shift ;;
        --apps-dir=*) APPS_DIR=${1#*=}; shift ;;
        --install-extension) EXTENSION_ONLY=1; shift ;;
        --no-notifier) NO_NOTIFIER=1; shift ;;
        --keep-notifier) KEEP_NOTIFIER=1; shift ;;
        --uninstall) UNINSTALL=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help) usage; exit 0 ;;
        --) shift; break ;;
        *) die "unknown argument: $1 (try --help)" ;;
    esac
done

[ "$(uname -s)" = "Darwin" ] || die "macOS only"
[ -n "$DEST" ] || die "--dir needs a non-empty path"

# Expand a leading ~ because the argument is not going through the shell.
case $DEST in
    "~") DEST=$HOME ;;
    "~/"*) DEST=$HOME/${DEST#~/} ;;
esac
case $APPS_DIR in
    "~") APPS_DIR=$HOME ;;
    "~/"*) APPS_DIR=$HOME/${APPS_DIR#~/} ;;
esac

if [ -z "$APPS_DIR" ]; then
    if [ -w /Applications ]; then
        APPS_DIR=/Applications
    else
        APPS_DIR=$HOME/Applications
    fi
fi

# A payload directory is used only when this script is a real file sitting next
# to a built app (or, for an old tarball, next to the loose binary). Piped in,
# $0 is the shell, so the release is downloaded.
PAYLOAD=
if [ -f "$0" ]; then
    case $0 in
        */*) SELF_DIR=$(cd "$(dirname "$0")" && pwd) ;;
        *) SELF_DIR=$(pwd) ;;
    esac
    if [ -d "$SELF_DIR/$APP" ]; then
        PAYLOAD=$SELF_DIR
    elif [ -d "$SELF_DIR/build/$APP" ]; then
        PAYLOAD=$SELF_DIR/build
    elif [ -f "$SELF_DIR/$BIN" ]; then
        PAYLOAD=$SELF_DIR
    fi
fi

check_pi() {
    if command -v pi >/dev/null 2>&1; then
        return 0
    fi
    for candidate in /opt/homebrew/bin/pi /usr/local/bin/pi "$HOME/.local/bin/pi"; do
        [ -x "$candidate" ] && return 0
    done
    say "warning: pi was not found on PATH. The overlay needs it at runtime;"
    say "         install pi or point PI_OVERLAY_PI at the binary."
}

installed_app() {
    for root in "$APPS_DIR" "$HOME/Applications" /Applications; do
        if [ -d "$root/$APP/Contents/Resources" ]; then
            printf '%s\n' "$root/$APP"
            return 0
        fi
    done
    return 1
}

install_app() {
    src=$1
    say "app: $APPS_DIR/$APP"
    run mkdir -p "$APPS_DIR"
    run rm -rf "$APPS_DIR/$APP"
    run cp -R "$src/$APP" "$APPS_DIR/"
    if [ "$DRY_RUN" -eq 0 ]; then
        # pi spawns the binary itself, so a Gatekeeper prompt could never be
        # answered: drop the quarantine flag from a downloaded bundle.
        xattr -dr com.apple.quarantine "$APPS_DIR/$APP" 2>/dev/null || true
        [ -x "$LSREGISTER" ] && "$LSREGISTER" -f "$APPS_DIR/$APP" >/dev/null 2>&1 || true
        if [ -d "$APPS_DIR/$APP/Contents/Resources/$NOTIFIER" ] && [ -x "$LSREGISTER" ]; then
            "$LSREGISTER" -f "$APPS_DIR/$APP/Contents/Resources/$NOTIFIER" >/dev/null 2>&1 || true
        fi
        if [ "$NO_NOTIFIER" -eq 1 ]; then
            rm -rf "$APPS_DIR/$APP/Contents/Resources/$NOTIFIER"
            say "notifications: disabled (--no-notifier)"
        fi
    elif [ "$NO_NOTIFIER" -eq 1 ]; then
        say "would: remove Contents/Resources/$NOTIFIER from the installed app"
    fi
}

install_extension() {
    app=
    if [ "$DRY_RUN" -eq 1 ]; then
        app="$APPS_DIR/$APP"
    else
        app=$(installed_app) \
            || die "no $APP found; install it first (run install.sh without --install-extension)"
    fi
    source=$app/Contents/Resources/extension.ts
    if [ "$DRY_RUN" -eq 0 ] && [ ! -f "$source" ]; then
        die "$app does not contain Contents/Resources/extension.ts"
    fi

    say "extension: $DEST/index.ts"
    run mkdir -p "$DEST"
    # The symlink points into the app bundle, so updating the app updates the
    # extension too; the extension directory never holds a second binary.
    run ln -sf "$source" "$DEST/index.ts"
}

# The 1.0.0 tarball (and anything that still has the loose layout) keeps
# working: binary, renderer and extension all copied into the extension dir.
install_legacy_payload() {
    src=$1
    for file in "$BIN" markdown-it.min.js extension.ts; do
        [ -f "$src/$file" ] || die "missing $file in $src"
    done

    say "install (legacy layout): $DEST"
    run mkdir -p "$DEST"
    run install -m 755 "$src/$BIN" "$DEST/$BIN"
    run install -m 644 "$src/markdown-it.min.js" "$DEST/markdown-it.min.js"
    run install -m 644 "$src/extension.ts" "$DEST/index.ts"
    for name in $LEGACY; do
        if [ -e "$DEST/$name" ] || [ -L "$DEST/$name" ]; then
            run rm -f "$DEST/$name"
        fi
    done
    run xattr -d com.apple.quarantine "$DEST/$BIN" 2>/dev/null || true

    if [ "$NO_NOTIFIER" -eq 1 ]; then
        say "notifications: skipped (--no-notifier)"
    elif [ -d "$src/$NOTIFIER" ]; then
        app_helper="$HOME/Applications/$NOTIFIER"
        run mkdir -p "$HOME/Applications"
        run rm -rf "$app_helper"
        run cp -R "$src/$NOTIFIER" "$HOME/Applications/"
        if [ "$DRY_RUN" -eq 0 ]; then
            xattr -dr com.apple.quarantine "$app_helper" 2>/dev/null || true
            [ -x "$LSREGISTER" ] && "$LSREGISTER" -f "$app_helper" >/dev/null 2>&1 || true
        fi
        say "notifications: installed $app_helper"
    else
        say "notifications: skipped (no $NOTIFIER in this payload)"
    fi
}

uninstall_payload() {
    if [ "$DRY_RUN" -eq 1 ]; then
        say "dry run: would uninstall $APP and the extension in $DEST"
    else
        say "uninstall: $APPS_DIR/$APP"
    fi
    if [ -d "$APPS_DIR/$APP" ]; then
        run rm -rf "$APPS_DIR/$APP"
    fi
    if [ "$APPS_DIR" != "$HOME/Applications" ] && [ -d "$HOME/Applications/$APP" ]; then
        run rm -rf "$HOME/Applications/$APP"
    fi

    say "uninstall: $DEST"
    for name in index.ts "$BIN" markdown-it.min.js $LEGACY; do
        if [ -e "$DEST/$name" ] || [ -L "$DEST/$name" ]; then
            run rm -f "$DEST/$name"
        fi
    done
    # Remove the directory only when nothing else is left in it.
    run rmdir "$DEST" 2>/dev/null || true

    if [ "$KEEP_NOTIFIER" -eq 1 ]; then
        say "notifications: kept $HOME/Applications/$NOTIFIER (--keep-notifier)"
    else
        helper="$HOME/Applications/$NOTIFIER"
        if [ -d "$helper" ]; then
            run rm -rf "$helper"
            if [ "$DRY_RUN" -eq 0 ]; then
                say "removed $helper"
            fi
        fi
    fi
    say "kept ~/.config/pi-overlay (profiles are not touched)"
}

resolve_tag() {
    if [ -n "$VERSION" ]; then
        case $VERSION in
            v*) printf '%s\n' "$VERSION" ;;
            *) printf 'v%s\n' "$VERSION" ;;
        esac
        return 0
    fi

    # releases/latest is a redirect to /releases/tag/<tag>; reading the final URL
    # avoids the API and its unauthenticated rate limit.
    effective=$(curl -fsSLI -o /dev/null -w '%{url_effective}' \
        "https://github.com/$REPO/releases/latest" 2>/dev/null || true)
    tag=${effective##*/}
    case $tag in
        v*) printf '%s\n' "$tag"; return 0 ;;
    esac
    case $effective in
        */releases|*/releases/) die "$REPO has no published releases yet (pass --version X.Y.Z)" ;;
    esac

    tag=$(curl -fsSL --proto '=https' --tlsv1.2 \
        "https://api.github.com/repos/$REPO/releases/latest" 2>/dev/null \
        | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
        | head -n 1)
    [ -n "$tag" ] || die "could not resolve the latest $REPO release (pass --version X.Y.Z)"
    printf '%s\n' "$tag"
}

verify_checksum() {
    file=$1
    sums=$2
    wanted=$3
    # Accept both "<hash>  <name>" and the older "<hash>  ../<name>" layout.
    expected=$(awk -v name="$wanted" '
        { n = $2; sub(/^.*\//, "", n); if (n == name) { print $1; exit } }
    ' "$sums")
    [ -n "$expected" ] || die "no checksum for $wanted in SHA256SUMS"
    actual=$(shasum -a 256 "$file" | awk '{ print $1 }')
    [ "$expected" = "$actual" ] \
        || die "checksum mismatch for $wanted (expected $expected, got $actual)"
    say "verified: sha256 $actual"
}

install_from_payload() {
    src=$1

    if [ "$EXTENSION_ONLY" -eq 0 ]; then
        if [ -d "$src/$APP" ]; then
            install_app "$src"
        else
            install_legacy_payload "$src"
            check_pi
            if [ "$DRY_RUN" -eq 1 ]; then
                say "dry run: no changes made"
            else
                say "next: restart pi (or /reload), then run /overlay"
            fi
            return 0
        fi
    fi

    install_extension
    check_pi
    if [ "$DRY_RUN" -eq 1 ]; then
        say "dry run: no changes made"
    else
        say "next: restart pi (or /reload), then run /overlay"
    fi
}

download_payload() {
    command -v curl >/dev/null 2>&1 || die "curl is required to download a release"

    tag=$(resolve_tag)
    ver=${tag#v}
    name="$BIN-$ver-macos-universal"
    asset="$name.tar.gz"
    base=${PI_OVERLAY_ASSET_BASE:-https://github.com/$REPO/releases/download/$tag}
    base=${base%/}

    say "release: $tag ($asset)"
    if [ "$DRY_RUN" -eq 1 ]; then
        say "would: download $base/$asset"
        say "would: download $base/SHA256SUMS"
        if [ "$EXTENSION_ONLY" -eq 1 ]; then
            say "would: verify SHA256 and link the extension in $DEST"
        else
            say "would: verify SHA256 and install into $APPS_DIR and $DEST"
        fi
        check_pi
        return 0
    fi

    tmp=$(mktemp -d "${TMPDIR:-/tmp}/pi-overlay.XXXXXX")
    trap 'rm -rf "$tmp"' EXIT INT HUP TERM

    # The default GitHub path is forced to HTTPS. PI_OVERLAY_ASSET_BASE exists
    # for mirrors and air-gapped installs and is trusted as given.
    flags="-fsSL"
    if [ -z "${PI_OVERLAY_ASSET_BASE:-}" ]; then
        flags="-fsSL --proto =https --tlsv1.2"
    fi
    # shellcheck disable=SC2086  # flags is a deliberate word list
    curl $flags -o "$tmp/$asset" "$base/$asset" \
        || die "could not download $base/$asset"
    # shellcheck disable=SC2086
    curl $flags -o "$tmp/SHA256SUMS" "$base/SHA256SUMS" \
        || die "could not download $base/SHA256SUMS"

    verify_checksum "$tmp/$asset" "$tmp/SHA256SUMS" "$asset"
    tar xzf "$tmp/$asset" -C "$tmp" || die "could not extract $asset"
    [ -d "$tmp/$name" ] || die "release archive does not contain $name/"
    install_from_payload "$tmp/$name"
}

if [ "$UNINSTALL" -eq 1 ]; then
    uninstall_payload
elif [ -n "$PAYLOAD" ]; then
    install_from_payload "$PAYLOAD"
else
    download_payload
fi
