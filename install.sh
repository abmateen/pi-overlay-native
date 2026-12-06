#!/bin/sh
# Installs pi-overlay-native, or bootstraps it from a GitHub release.
#
#   # from an unpacked release tarball (uses the files next to this script)
#   ./install.sh
#
#   # one-liner: latest release, checksum-verified, then installed
#   curl -fsSL https://raw.githubusercontent.com/abmateen/pi-overlay-native/main/install.sh | sh
#
#   # pinned to a tag (recommended for scripts)
#   curl -fsSL https://raw.githubusercontent.com/abmateen/pi-overlay-native/v1.0.0/install.sh \
#     | sh -s -- --version 1.0.0
#
#   # remove it again
#   ./install.sh --uninstall
#
# The script is dual-mode: run from a directory that holds the built binary it
# installs those files; run through a pipe it downloads the release tarball,
# checks it against the release's SHA256SUMS, and installs the extracted copy.
set -eu

REPO=${PI_OVERLAY_REPO:-abmateen/pi-overlay-native}
BIN=pi-overlay-native
LEGACY="pi-oui pi-overlay tty_overlay_native"
DEFAULT_DEST=$HOME/.pi/agent/extensions/tty-overlay

VERSION=${PI_OVERLAY_VERSION:-}
DEST=${PI_OVERLAY_EXT_DIR:-$DEFAULT_DEST}
UNINSTALL=0
DRY_RUN=0
NO_NOTIFIER=${PI_OVERLAY_NO_NOTIFIER:-0}
KEEP_NOTIFIER=0

usage() {
    cat <<'EOF'
usage: install.sh [options]

  --version X.Y.Z     release to download (default: latest; env PI_OVERLAY_VERSION)
  --dir PATH          extension directory (default ~/.pi/agent/extensions/tty-overlay;
                      env PI_OVERLAY_EXT_DIR)
  --no-notifier       do not install PiOverlayNotifier.app
  --keep-notifier     with --uninstall: keep ~/Applications/PiOverlayNotifier.app
  --uninstall         remove the installed payload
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
        --version|--dir)
            [ $# -ge 2 ] || die "$1 needs a value"
            if [ "$1" = "--version" ]; then
                VERSION=$2
            else
                DEST=$2
            fi
            shift 2
            ;;
        --version=*) VERSION=${1#*=}; shift ;;
        --dir=*) DEST=${1#*=}; shift ;;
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

# A payload directory is used only when this script is a real file sitting next
# to a built binary. Piped in, $0 is the shell, so the release is downloaded.
PAYLOAD=
if [ -f "$0" ]; then
    case $0 in
        */*) SELF_DIR=$(cd "$(dirname "$0")" && pwd) ;;
        *) SELF_DIR=$(pwd) ;;
    esac
    if [ -f "$SELF_DIR/$BIN" ]; then
        PAYLOAD=$SELF_DIR
    fi
fi

notifier_dir() { printf '%s\n' "$HOME/Applications/PiOverlayNotifier.app"; }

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

install_notifier() {
    src=$1
    if [ "$NO_NOTIFIER" -eq 1 ]; then
        say "notifications: skipped (--no-notifier)"
        return 0
    fi
    if [ ! -d "$src/PiOverlayNotifier.app" ]; then
        say "notifications: skipped (no PiOverlayNotifier.app in this payload)"
        return 0
    fi
    app=$(notifier_dir)
    run mkdir -p "$HOME/Applications"
    run rm -rf "$app"
    run cp -R "$src/PiOverlayNotifier.app" "$HOME/Applications/"
    if [ "$DRY_RUN" -eq 0 ]; then
        # macOS only lets a real bundle post notifications, and a bundle that
        # came from a browser download is quarantined.
        xattr -dr com.apple.quarantine "$app" 2>/dev/null || true
        LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
        [ -x "$LSREGISTER" ] && "$LSREGISTER" -f "$app" >/dev/null 2>&1 || true
    fi
    say "notifications: installed $app"
}

install_payload() {
    src=$1
    for file in "$BIN" markdown-it.min.js extension.ts; do
        [ -f "$src/$file" ] || die "missing $file in $src"
    done

    say "install: $DEST"
    run mkdir -p "$DEST"
    run install -m 755 "$src/$BIN" "$DEST/$BIN"
    run install -m 644 "$src/markdown-it.min.js" "$DEST/markdown-it.min.js"
    run install -m 644 "$src/extension.ts" "$DEST/index.ts"
    for name in $LEGACY; do
        if [ -e "$DEST/$name" ] || [ -L "$DEST/$name" ]; then
            run rm -f "$DEST/$name"
        fi
    done
    # pi spawns the overlay itself, so there is no window in which a Gatekeeper
    # prompt could be answered: a quarantined binary would just fail to launch.
    run xattr -d com.apple.quarantine "$DEST/$BIN" 2>/dev/null || true

    install_notifier "$src"
    check_pi
    if [ "$DRY_RUN" -eq 1 ]; then
        say "dry run: would install into $DEST"
    else
        say "installed into $DEST"
        say "next: restart pi (or /reload), then run /overlay"
    fi
}

uninstall_payload() {
    if [ "$DRY_RUN" -eq 1 ]; then
        say "dry run: would uninstall from $DEST"
    else
        say "uninstall: $DEST"
    fi
    for name in "$BIN" index.ts markdown-it.min.js $LEGACY; do
        if [ -e "$DEST/$name" ] || [ -L "$DEST/$name" ]; then
            run rm -f "$DEST/$name"
        fi
    done
    # Remove the directory only when nothing else is left in it.
    run rmdir "$DEST" 2>/dev/null || true

    if [ "$KEEP_NOTIFIER" -eq 1 ]; then
        say "notifications: kept $(notifier_dir) (--keep-notifier)"
    else
        app=$(notifier_dir)
        if [ -d "$app" ]; then
            run rm -rf "$app"
            say "removed $app"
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
        say "would: verify SHA256 and install into $DEST"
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
    [ -f "$tmp/$name/$BIN" ] || die "release archive does not contain $name/$BIN"
    install_payload "$tmp/$name"
}

if [ "$UNINSTALL" -eq 1 ]; then
    uninstall_payload
elif [ -n "$PAYLOAD" ]; then
    install_payload "$PAYLOAD"
else
    download_payload
fi
