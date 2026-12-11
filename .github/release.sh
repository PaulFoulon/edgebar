#!/bin/bash
# Packages a release of EdgeBar, as .github/workflows/release.yml does on a GitHub macOS runner (it also runs on a
# Mac): builds the app signed with the EdgeBar certificate, zips it, signs the zip for Sparkle, checks that signature
# against the public key the app holds, and writes the update feed.
#
# Usage: .github/release.sh <version>        e.g. .github/release.sh 1.2.0 for the tag v1.2.0
# Environment (the repository secrets, in the workflow):
#   EDGEBAR_CERTIFICATE_P12        the EdgeBar certificate with its private key: .p12 file, in base64
#   EDGEBAR_CERTIFICATE_PASSWORD   the password of that .p12
#   SPARKLE_PRIVATE_KEY            the Sparkle private key, as exported by generate_keys -x
# Output, in dist/: EdgeBar.zip and appcast.xml, the two files of the GitHub release v<version>.
#
# The certificate goes into a temporary keychain, deleted at the end. Every release must be signed with the same
# certificate: macOS then keeps the Accessibility permission across updates. The script stops if the app's identity
# (designated requirement) is not the expected one, so that a new certificate is never used by mistake.
set -Eeuo pipefail
cd "$(dirname "$0")/.."

EXPECTED_REQUIREMENT='identifier "local.edgebar.app" and certificate leaf = H"0f2753f91e7e22a0e366b93717fd526cefd2cdaf"'
SIGN_UPDATE_SHA256=43c249771bafc3aa581228abae00731a012d324691b8292860896635050be76b
APP=EdgeBar.app

die() { echo "release: $1" >&2; exit 1; }
step() { echo; echo "== $1"; }

V="${1:-}"
[[ "$V" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || { echo "usage: .github/release.sh <version, e.g. 1.2.0>" >&2; exit 2; }
for v in EDGEBAR_CERTIFICATE_P12 EDGEBAR_CERTIFICATE_PASSWORD SPARKLE_PRIVATE_KEY; do
    [ -n "${!v:-}" ] || die "$v is not set"
done

# The feed the app reads gives the repository: https://github.com/<owner>/<name>/releases/latest/download/appcast.xml
FEED=$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' src/EdgeBar/Info.plist)
[[ "$FEED" =~ ^https://github\.com/([^/]+/[^/]+)/releases/latest/download/appcast\.xml$ ]] \
    || die "unexpected SUFeedURL in src/EdgeBar/Info.plist: $FEED"
REPO="${BASH_REMATCH[1]}"
if [ -n "${GITHUB_REPOSITORY:-}" ] \
    && [ "$(tr '[:upper:]' '[:lower:]' <<<"$GITHUB_REPOSITORY")" != "$(tr '[:upper:]' '[:lower:]' <<<"$REPO")" ]; then
    die "SUFeedURL points to $REPO, not to this repository ($GITHUB_REPOSITORY)"
fi

# ---- Temporary keychain with the EdgeBar certificate -----------------------------------------------------------------
step "Signing certificate"
TMP=$(mktemp -d -t edgebar-release)
KC="$TMP/edgebar-signing.keychain-db"
KC_PASSWORD=$(uuidgen)
ORIGINAL=()
while IFS= read -r l; do
    l="${l#"${l%%[![:space:]]*}"}"; ORIGINAL+=("${l//\"/}")
done < <(security list-keychains -d user)
cleanup() {
    security delete-keychain "$KC" 2>/dev/null || true
    security list-keychains -d user -s ${ORIGINAL[@]+"${ORIGINAL[@]}"} 2>/dev/null || true
    rm -rf "$TMP"
}
trap cleanup EXIT
security create-keychain -p "$KC_PASSWORD" "$KC"
security set-keychain-settings -lut 3600 "$KC"
security unlock-keychain -p "$KC_PASSWORD" "$KC"
printf '%s' "$EDGEBAR_CERTIFICATE_P12" | base64 --decode >"$TMP/edgebar.p12"
security import "$TMP/edgebar.p12" -k "$KC" -P "$EDGEBAR_CERTIFICATE_PASSWORD" -T /usr/bin/codesign >/dev/null
rm -f "$TMP/edgebar.p12"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KC_PASSWORD" "$KC" >/dev/null
security list-keychains -d user -s "$KC" ${ORIGINAL[@]+"${ORIGINAL[@]}"}   # codesign looks in the search list
IDENTITY=$(security find-identity -p codesigning "$KC" | awk '/"EdgeBar"/ { print $2; exit }')
[ -n "$IDENTITY" ] || die "no \"EdgeBar\" code signing identity in EDGEBAR_CERTIFICATE_P12"
echo "EdgeBar certificate $IDENTITY, in a temporary keychain"

# ---- Build -----------------------------------------------------------------------------------------------------------
step "Building EdgeBar $V"
# the build (and the .NET package restore it may run) never sees the secrets
env -u EDGEBAR_CERTIFICATE_P12 -u EDGEBAR_CERTIFICATE_PASSWORD -u SPARKLE_PRIVATE_KEY \
    EDGEBAR_VERSION="$V" SIGN_IDENTITY="$IDENTITY" .github/build.sh

step "Checking the app"
REQUIREMENT=$(codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => //p')
[ "$REQUIREMENT" = "$EXPECTED_REQUIREMENT" ] || die "unexpected identity: $REQUIREMENT
(expected: $EXPECTED_REQUIREMENT). A new certificate or bundle identifier makes every user allow Accessibility
again: if that is intended, update EXPECTED_REQUIREMENT in this script."
echo "identity: $REQUIREMENT"
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist"; }
[ "$(plist CFBundleShortVersionString)" = "$V" ] && [ "$(plist CFBundleVersion)" = "$V" ] \
    || die "wrong version in the app"
[ "$(plist SUFeedURL)" = "$FEED" ] || die "the app does not hold the update feed"
PUBLIC_KEY=$(plist SUPublicEDKey)
MINIMUM_OS=$(plist LSMinimumSystemVersion)
echo "version $V, update feed $FEED"

# ---- Zip and Sparkle signature ---------------------------------------------------------------------------------------
step "Packaging"
rm -rf dist && mkdir dist
ditto -c -k --sequesterRsrc --keepParent "$APP" dist/EdgeBar.zip
tar -xJf src/sparkle/Sparkle-2.10.1-framework.tar.xz -C "$TMP" bin/sign_update
echo "$SIGN_UPDATE_SHA256  $TMP/bin/sign_update" | shasum -a 256 -c - >/dev/null || die "wrong sign_update checksum"
SIGNATURE=$(printf '%s' "$SPARKLE_PRIVATE_KEY" | "$TMP/bin/sign_update" --ed-key-file - -p dist/EdgeBar.zip)
LENGTH=$(stat -f %z dist/EdgeBar.zip)

# What the installed app will check: the signature against the public key it holds (SUPublicEDKey).
cat >"$TMP/verify.swift" <<'SWIFT'
import CryptoKit
import Foundation
let a = CommandLine.arguments
guard a.count == 4, let k = Data(base64Encoded: a[1]), let s = Data(base64Encoded: a[2]),
      let data = FileManager.default.contents(atPath: a[3]),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: k) else { exit(2) }
exit(key.isValidSignature(s, for: data) ? 0 : 1)
SWIFT
swiftc -O "$TMP/verify.swift" -o "$TMP/verify" || die "cannot compile the signature check"
"$TMP/verify" "$PUBLIC_KEY" "$SIGNATURE" dist/EdgeBar.zip \
    || die "the Sparkle signature does not match the public key in Info.plist (SUPublicEDKey)"
echo "EdgeBar.zip: $LENGTH bytes, Sparkle signature checked against SUPublicEDKey"

# ---- Update feed -----------------------------------------------------------------------------------------------------
PUBLISHED=$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')
cat >dist/appcast.xml <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
    <channel>
        <title>EdgeBar</title>
        <link>https://github.com/$REPO</link>
        <item>
            <title>EdgeBar $V</title>
            <pubDate>$PUBLISHED</pubDate>
            <sparkle:version>$V</sparkle:version>
            <sparkle:shortVersionString>$V</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>$MINIMUM_OS</sparkle:minimumSystemVersion>
            <sparkle:fullReleaseNotesLink>https://github.com/$REPO/releases/tag/v$V</sparkle:fullReleaseNotesLink>
            <enclosure url="https://github.com/$REPO/releases/download/v$V/EdgeBar.zip" length="$LENGTH"
                       type="application/octet-stream" sparkle:edSignature="$SIGNATURE"/>
        </item>
    </channel>
</rss>
XML
xmllint --noout dist/appcast.xml
echo "appcast.xml: EdgeBar $V, for https://github.com/$REPO/releases/tag/v$V"

step "Done: dist/EdgeBar.zip and dist/appcast.xml"
