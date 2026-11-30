#!/bin/zsh
# DumpApp installer.
#
#   ./install.sh               build, sign, install to ~/Applications and launch
#   ./install.sh --no-run      same, without launching
#   ./install.sh --reset-permission
#                              also clear DumpApp's Screen Recording entry so macOS asks once, fresh
#   ./install.sh --uninstall   quit and remove DumpApp, its permission entry and signing keychain
#                              (your screenshots are kept)
#
# Why the signing step matters: macOS ties the Screen Recording permission to the app's
# code signature. An ad-hoc signature changes on every build, so each build looked like a
# new app and the permission had to be granted again. Signing every build with the same
# certificate keeps the permission across rebuilds.
set -euo pipefail
cd "$(dirname "$0")"

# The bundle ID keeps its original value: macOS ties the Screen Recording permission and the
# saved settings to it, so changing it would reset both.
BUNDLE_ID=local.snapr
IDENTITY="DumpApp Dev"
LEGACY_IDENTITY="Snapr Dev"          # certificate made before the rename; reused so the permission sticks
DEST="$HOME/Applications/DumpApp.app"
LEGACY_APP="$HOME/Applications/Snapr.app"
SUPPORT="$HOME/Library/Application Support/DumpApp"
KEYCHAIN="$SUPPORT/signing.keychain-db"
KEYCHAIN_PW_FILE="$SUPPORT/signing.pw"

RUN=1 RESET=0 UNINSTALL=0
for arg in "$@"; do
    case $arg in
        --no-run) RUN=0 ;;
        --reset-permission) RESET=1 ;;
        --uninstall) UNINSTALL=1 ;;
        -h|--help) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown option: $arg (try --help)"; exit 1 ;;
    esac
done

step() { print -P "%F{magenta}▸%f %B$1%b"; }
note() { print -P "  %F{cyan}$1%f"; }

quit_running() {
    osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
    for _ in {1..20}; do pgrep -xq "DumpApp|Snapr" || return 0; sleep 0.1; done
    pkill -x DumpApp 2>/dev/null || true
    pkill -x Snapr 2>/dev/null || true
}

if (( UNINSTALL )); then
    step "Uninstalling DumpApp"
    quit_running
    rm -rf "$DEST" "$LEGACY_APP"
    tccutil reset ScreenCapture "$BUNDLE_ID" >/dev/null 2>&1 || true
    [[ -f "$KEYCHAIN" ]] && security delete-keychain "$KEYCHAIN" 2>/dev/null || true
    rm -rf "$SUPPORT"
    note "Removed the app, its Screen Recording entry and the signing keychain."
    note "Screenshots were kept. If you created \"$IDENTITY\" in your login keychain earlier,"
    note "you can delete it in Keychain Access."
    exit 0
fi

# ── 1. Signing identity ────────────────────────────────────────────────────────
# Use an existing identity (the pre-rename "Snapr Dev" first, so the permission is kept), otherwise
# create one in a private keychain that is only used for this, not your login keychain.
SIGN_ARGS=()
if security find-identity -p codesigning | grep -q "\"$LEGACY_IDENTITY\""; then
    IDENTITY="$LEGACY_IDENTITY"
fi
if security find-identity -p codesigning | grep -q "\"$IDENTITY\""; then
    SIGN_ARGS=(--sign "$IDENTITY")
else
    if [[ ! -f "$KEYCHAIN" || ! -f "$KEYCHAIN_PW_FILE" ]]; then
        step "Creating a local signing certificate (one time)"
        mkdir -p "$SUPPORT"
        [[ -f "$KEYCHAIN" ]] && security delete-keychain "$KEYCHAIN" 2>/dev/null || true
        TMP=$(mktemp -d)
        trap 'rm -rf "$TMP"' EXIT
        (umask 077; /usr/bin/openssl rand -hex 24 > "$KEYCHAIN_PW_FILE")
        /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
            -subj "/CN=$IDENTITY" \
            -addext "keyUsage=critical,digitalSignature" \
            -addext "extendedKeyUsage=critical,codeSigning" \
            -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
        /usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
            -name "$IDENTITY" -out "$TMP/cert.p12" -passout pass:dumpapp 2>/dev/null
        security create-keychain -p "$(<"$KEYCHAIN_PW_FILE")" "$KEYCHAIN"
        security set-keychain-settings "$KEYCHAIN"          # never auto-lock
        security unlock-keychain -p "$(<"$KEYCHAIN_PW_FILE")" "$KEYCHAIN"
        security import "$TMP/cert.p12" -k "$KEYCHAIN" -P dumpapp -T /usr/bin/codesign >/dev/null
        security set-key-partition-list -S apple-tool:,apple:,codesign: -s \
            -k "$(<"$KEYCHAIN_PW_FILE")" "$KEYCHAIN" >/dev/null
        note "Stored in ${SUPPORT/#$HOME/~} (used only to sign DumpApp)."
    fi
    security unlock-keychain -p "$(<"$KEYCHAIN_PW_FILE")" "$KEYCHAIN"
    SIGN_ARGS=(--sign "$IDENTITY" --keychain "$KEYCHAIN")
fi

# ── 2. Build ───────────────────────────────────────────────────────────────────
step "Building"
swift build -c release 2>&1 | grep -E "error|warning:|Compiling|Build complete" || true
[[ ${pipestatus[1]} -eq 0 ]] || { echo "Build failed."; exit 1; }

APP=build/DumpApp.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/DumpApp "$APP/Contents/MacOS/DumpApp"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

step "Signing as \"$IDENTITY\""
codesign --force "${SIGN_ARGS[@]}" --identifier "$BUNDLE_ID" "$APP" 2>/dev/null
codesign --verify "$APP"
NEW_REQ=$(codesign -d -r- "$APP" 2>/dev/null | sed -n 's/^designated => //p')

# ── 3. Permission bookkeeping ──────────────────────────────────────────────────
# If the installed copy was signed differently (first install, or the old ad-hoc builds),
# the existing Screen Recording entry belongs to that old signature: it can show as "on"
# in System Settings while macOS keeps asking. Clear it once so the next grant sticks.
OLD_REQ=""
INSTALLED="$DEST"
[[ -d "$INSTALLED" ]] || INSTALLED="$LEGACY_APP"   # first install after the rename: compare with Snapr.app
[[ -d "$INSTALLED" ]] && OLD_REQ=$(codesign -d -r- "$INSTALLED" 2>/dev/null | sed -n 's/^designated => //p') || true
if (( RESET )) || [[ "$OLD_REQ" != "$NEW_REQ" ]]; then
    tccutil reset ScreenCapture "$BUNDLE_ID" >/dev/null 2>&1 || true
    PERMISSION_RESET=1
else
    PERMISSION_RESET=0
fi

# ── 4. Install ─────────────────────────────────────────────────────────────────
step "Installing to ${DEST/#$HOME/~}"
quit_running
mkdir -p "${DEST:h}"
rm -rf "$DEST"
ditto "$APP" "$DEST"
# Remove the pre-rename copy so there are never two apps with the same bundle ID.
if [[ -d "$LEGACY_APP" ]]; then rm -rf "$LEGACY_APP"; note "Removed the old Snapr.app"; fi

if (( RUN )); then
    step "Launching"
    open "$DEST"
fi

echo
if (( PERMISSION_RESET )); then
    note "Screen Recording: macOS will ask once on your first capture (⌘⇧1 / ⌘⇧2)."
    note "Turn DumpApp on, then choose \"Quit & Reopen\" when asked. Later rebuilds keep the permission."
else
    note "Screen Recording permission kept from the previous install."
fi
