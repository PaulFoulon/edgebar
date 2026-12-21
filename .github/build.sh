#!/bin/bash
# Builds and signs the app: EdgeBar.app, at the root of the repository (.github/build.sh). The sources are in src/.
# The app is assembled in a hidden folder (.build) and only put in place once complete: until then, an older
# EdgeBar.app stays as it was, and Finder never shows a half-built app.
# Requirements: macOS 13 or later on Apple silicon with the Xcode command line tools (swiftc).
# Optional: .NET 8 SDK to rebuild the OpenTabletDriver plugin from source (a prebuilt copy is used otherwise), and
# a RISC-V compiler (brew install riscv64-elf-gcc) to rebuild the touch panel firmware and compare it with the
# tested image.
# Tool output is kept in a temporary file, shown only if a step fails, and deleted at the end.
#
# Local build (default): signed with this Mac's "Apple Development" certificate if there is one, otherwise ad hoc;
# the app does not check for updates. Release build (.github/release.sh): EDGEBAR_VERSION=1.2.3 sets the version and
# keeps the update check, and SIGN_IDENTITY must name the EdgeBar certificate.
set -Eeo pipefail
cd "$(dirname "$0")/.."   # the root of the repository
FINAL="EdgeBar.app"
WORK=".build"
APP="$WORK/EdgeBar.app"
LOG=$(mktemp -t edgebar-build)
trap 'rm -f "$LOG"; rm -rf "$WORK"' EXIT
STEPS=11
STEP=0

# ---- Display -------------------------------------------------------------------------------------------
if [ -t 1 ]; then B=$'\e[1m'; DIM=$'\e[2m'; GRN=$'\e[32m'; RED=$'\e[31m'; YEL=$'\e[33m'; RST=$'\e[0m'
else B=""; DIM=""; GRN=""; RED=""; YEL=""; RST=""; fi
START=$SECONDS
step() { STEP=$((STEP + 1)); STEP_NAME="$1"; STEP_START=$SECONDS; : >"$LOG"; echo "${B}[$STEP/$STEPS] $1${RST}"; }
ok()   { echo "      ${GRN}✓${RST} $1 ${DIM}($((SECONDS - STEP_START)) s)${RST}"; }
info() { echo "      ${DIM}· $1${RST}"; }
warn() { echo "      ${YEL}!${RST} $1"; }
fail() {
    trap - ERR
    echo "      ${RED}✗ $1${RST}"
    if [ -s "$LOG" ]; then echo "${DIM}--- output of this step ---${RST}"; tail -n 20 "$LOG"; fi
    echo "${RED}${B}Build failed at step $STEP/$STEPS: $STEP_NAME${RST}"
    exit 1
}
trap 'fail "unexpected error (see above)"' ERR
run() { "$@" >>"$LOG" 2>&1; }   # runs a tool quietly; its output is shown only if the step fails

echo "${B}Building EdgeBar${RST}"

# ---- 1. Tools ------------------------------------------------------------------------------------------
step "Checking the tools"
[ "$(uname -s)" = Darwin ] || fail "macOS is required"
command -v swiftc >/dev/null || fail "swiftc not found: install the Xcode command line tools (xcode-select --install)"
info "macOS $(sw_vers -productVersion) · $(uname -m) · $(swiftc --version 2>/dev/null | head -n 1 | sed 's/ (.*//')"
[ "$(uname -m)" = arm64 ] || warn "this Mac is not Apple silicon: the app is built for Apple silicon only"
if [ -n "${EDGEBAR_VERSION:-}" ]; then
    [[ "$EDGEBAR_VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || fail "EDGEBAR_VERSION must look like 1.2 or 1.2.3"
    [ -n "${SIGN_IDENTITY:-}" ] && [ "$SIGN_IDENTITY" != "-" ] \
        || fail "a release build must be signed with the EdgeBar certificate: set SIGN_IDENTITY"
    info "release build $EDGEBAR_VERSION"
fi
ok "tools found"

# ---- 2. Build folder -----------------------------------------------------------------------------------
step "Preparing the build folder"
running() { pgrep -qf "^$PWD/$FINAL/Contents/MacOS/"; }
running && fail "EdgeBar is running from this folder: quit it, then build again"
rm -rf "$WORK" 2>/dev/null || fail "cannot remove $WORK (owned by another user?): delete it, then build again"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers" "$APP/Contents/Frameworks"
ok "hidden folder $WORK"

# ---- 3. OpenTabletDriver -------------------------------------------------------------------------------
# OpenTabletDriver (LGPL-3.0), used only by the optional Wacom tablet setting. Only its background driver
# (OpenTabletDriver.Daemon) is needed: it ships in src/otd-edge/, unmodified, taken from the official 0.6.8.1
# macOS arm64 release (see src/otd-edge/NOTICE-OpenTabletDriver.txt). Nothing is downloaded.
step "Unpacking the OpenTabletDriver driver"
OTD_DAEMON_SHA256=145dfb3be3a89d9693eab54bdf6c1f76a6c9d2eb63e0763e176c6df984c1de75
OTD="$APP/Contents/Helpers/OpenTabletDriver.app/Contents"
mkdir -p "$OTD/MacOS"
run tar -xJf src/otd-edge/OpenTabletDriver.Daemon-0.6.8.1-osx-arm64.tar.xz -C "$OTD/MacOS" \
    || fail "cannot unpack src/otd-edge/OpenTabletDriver.Daemon-0.6.8.1-osx-arm64.tar.xz"
echo "$OTD_DAEMON_SHA256  $OTD/MacOS/OpenTabletDriver.Daemon" | shasum -a 256 -c - >/dev/null 2>&1 \
    || fail "wrong OpenTabletDriver checksum"
info "checksum verified"
cat > "$OTD/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>OpenTabletDriver.Daemon</string>
    <key>CFBundleIdentifier</key><string>net.opentabletdriver</string>
    <key>CFBundleName</key><string>OpenTabletDriver</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.6.8.1</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
# Its own (ad hoc) signature was made for the full OpenTabletDriver.app: sign this smaller bundle ad hoc again.
run codesign -fs - "$APP/Contents/Helpers/OpenTabletDriver.app" || fail "cannot sign OpenTabletDriver.app"
cp src/otd-edge/LICENSE-OpenTabletDriver-LGPL-3.0.txt src/otd-edge/LICENSE-GPL-3.0.txt src/otd-edge/NOTICE-OpenTabletDriver.txt \
    "$APP/Contents/Resources/"
ok "OpenTabletDriver 0.6.8.1 ($(du -sh "$APP/Contents/Helpers/OpenTabletDriver.app" | cut -f1 | tr -d ' '))"

# ---- 4. Sparkle ----------------------------------------------------------------------------------------
# Sparkle (MIT), the update framework: it ships in src/sparkle/, unmodified, taken from the official 2.10.1 release
# (see src/sparkle/NOTICE-Sparkle.txt). Nothing is downloaded. Only release builds check for updates.
step "Unpacking Sparkle"
SPARKLE_SHA256=9c78b2046e7637efeb8ca505d63170bc1557651925dbbfd45ac236845732b05a
mkdir -p "$WORK/sparkle"
run tar -xJf src/sparkle/Sparkle-2.10.1-framework.tar.xz -C "$WORK/sparkle" \
    || fail "cannot unpack src/sparkle/Sparkle-2.10.1-framework.tar.xz"
echo "$SPARKLE_SHA256  $WORK/sparkle/Sparkle.framework/Versions/B/Sparkle" | shasum -a 256 -c - >/dev/null 2>&1 \
    || fail "wrong Sparkle checksum"
info "checksum verified"
run ditto "$WORK/sparkle/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework" || fail "cannot copy Sparkle"
cp src/sparkle/LICENSE-Sparkle.txt src/sparkle/NOTICE-Sparkle.txt "$APP/Contents/Resources/"
ok "Sparkle 2.10.1"

# ---- 5. Resources and touch firmware -------------------------------------------------------------------
step "Copying the resources and the touch panel firmware"
cp src/EdgeBar/Info.plist "$APP/Contents/"
if [ -n "${EDGEBAR_VERSION:-}" ]; then
    run /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $EDGEBAR_VERSION" \
        -c "Set :CFBundleVersion $EDGEBAR_VERSION" "$APP/Contents/Info.plist" || fail "cannot set the version"
    info "version $EDGEBAR_VERSION, checks for updates"
else
    # a local build never goes on the network: without SUFeedURL, the app starts no updater (MisesAJour.swift)
    run /usr/libexec/PlistBuddy -c "Delete :SUFeedURL" "$APP/Contents/Info.plist" || fail "cannot edit Info.plist"
    info "local build: no update check"
fi
cp src/EdgeBar/icon/AppIcon.icns "$APP/Contents/Resources/"
cp src/Resources/logo_smiley_672x342.png "$APP/Contents/Resources/"
# Open-source touch panel firmware (GPL-3.0), shipped exactly as tested. The app checks this checksum again
# before writing it to the touch panel.
FW_IMAGE=src/Resources/touch-firmware-v0.4.bin
FW_SHA256=c6ff7656638f28d976afb5e130e93e6de7c5c0f205c8ab76517ee3a9255d4a91
echo "$FW_SHA256  $FW_IMAGE" | shasum -a 256 -c - >/dev/null 2>&1 || fail "wrong touch firmware checksum"
info "touch firmware v0.4 checksum verified"
cp "$FW_IMAGE" "$APP/Contents/Resources/"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
ok "icon, logo, firmware, licenses"

# ---- 6. Touch firmware source --------------------------------------------------------------------------
# The source of that firmware is in src/touch-firmware/ (GPL-3.0). With a RISC-V compiler, its tests run and it is
# rebuilt, then compared with the tested image above. The tested image is always the one shipped.
step "Checking the touch panel firmware against its source"
FW_BUILT=src/touch-firmware/build/touch-firmware_final_0x1000.bin
if ! command -v riscv64-elf-gcc >/dev/null; then
    ok "skipped: no RISC-V compiler (brew install riscv64-elf-gcc), the tested image is used"
elif run src/touch-firmware/build.sh final; then
    info "$(awk '/test\(s\)/ { n += $1 } END { print n + 0 }' "$LOG") firmware tests passed"
    if cmp -s "$FW_BUILT" "$FW_IMAGE"; then
        ok "rebuilt from src/touch-firmware: identical to the tested image"
    else
        warn "rebuilt from src/touch-firmware, but different from the tested image (another compiler version,"
        warn "or a change in the source): the tested image is used"
        ok "tested image kept"
    fi
else
    warn "the firmware tests or build failed, the tested image is used:"
    { grep -E "STOP|failure|error" "$LOG" | awk '!seen[$0]++' | head -n 5 || tail -n 5 "$LOG"; } | sed "s/^/        /"
    ok "tested image kept"
fi

# ---- 7–8. Swift ----------------------------------------------------------------------------------------
# Runs on macOS 13 or later (LSMinimumSystemVersion in Info.plist), Apple silicon.
TARGET=arm64-apple-macos13.0
step "Compiling the app"
info "$(ls src/EdgeBar/*.swift | wc -l | tr -d ' ') Swift files, for macOS 13 or later (this takes a moment)"
run swiftc -O -target $TARGET src/EdgeBar/*.swift -o "$APP/Contents/MacOS/EdgeBar" \
    -F "$WORK/sparkle" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    || fail "Swift compilation failed"
ok "EdgeBar"

# Guardian: restores the Wacom tablet, OpenTabletDriver, the Edge and the menu bar settings if the app stops without
# doing it.
step "Compiling the guardian"
run swiftc -O -target $TARGET src/EdgeBar/Gardien/main.swift src/EdgeBar/Restauration.swift \
    -o "$APP/Contents/MacOS/EdgeBarGuardian" || fail "Swift compilation failed"
ok "EdgeBarGuardian"

# ---- 9. OpenTabletDriver plugin ------------------------------------------------------------------------
# "Edge below the Mac" plugin (src/otd-edge/, GPL-3.0): rebuilt if .NET is installed, otherwise the prebuilt copy is used.
step "Adding the OpenTabletDriver plugin"
if command -v dotnet >/dev/null && (cd src/otd-edge && dotnet build -c Release -nologo -v q) >>"$LOG" 2>&1; then
    cp src/otd-edge/bin/Release/net8.0/EdgeSousLeMac.dll "$APP/Contents/Resources/"
    ok "rebuilt from source with .NET"
else
    if command -v dotnet >/dev/null; then
        warn ".NET build failed, using the prebuilt plugin:"
        { grep -i "error" "$LOG" | awk '!seen[$0]++' | head -n 5 || tail -n 5 "$LOG"; } | sed "s/^/        /"
    fi
    cp src/otd-edge/prebuilt/EdgeSousLeMac.dll "$APP/Contents/Resources/"
    ok "prebuilt copy (src/otd-edge/prebuilt)"
fi

# ---- 10. Signing ---------------------------------------------------------------------------------------
# With the certificate named by SIGN_IDENTITY (release builds: the EdgeBar certificate), otherwise with the Mac's
# "Apple Development" certificate if there is one: either way macOS keeps the Accessibility permission between builds
# signed with the same certificate. Otherwise ad hoc signing (permission to grant again after each build).
# Sparkle.framework keeps its original ad hoc signature.
step "Signing"
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/ {print $2; exit}' || true)}"
if [ -n "$IDENTITY" ] && [ "$IDENTITY" != "-" ]; then
    run codesign -f -s "$IDENTITY" "$APP" || fail "signing failed"
    WHO="certificate \"$(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -n 1 | sed 's/:.*//')\""
else
    run codesign -fs - "$APP" || fail "signing failed"
    WHO="ad hoc (no Apple Development certificate: Accessibility must be allowed again after each build)"
fi
run codesign --verify --deep --strict "$APP" || fail "the signature does not verify"
ok "$WHO"

# ---- 11. Put the app in place -------------------------------------------------------------------------
step "Putting EdgeBar.app in place"
running && fail "EdgeBar was started from this folder during the build: quit it, then build again"
rm -rf "$FINAL" 2>/dev/null || fail "cannot remove the old $FINAL (owned by another user?): delete it, then build again"
mv "$APP" "$FINAL"
ok "$FINAL"

trap - ERR
APP="$FINAL"
echo
echo "${GRN}${B}Built: $APP${RST} ${DIM}($(du -sh "$APP" | cut -f1 | tr -d ' '), $((SECONDS - START)) s)${RST}"
echo "Open it, then allow it in System Settings → Privacy & Security → Accessibility."
