#!/bin/sh
# For the maintainer: makes helper/photo-skill-helper.zip, the signed and notarized helper photokit.sh
# installs. Run it after changing photokit.swift, and commit helper/. usage: sh package-helper.sh
# Needs rcodesign, a Developer ID .p12 (its password in <file>.pass) and an App Store Connect API key.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
ASC=${ASC_DIR:-"$HOME/.appstoreconnect"}
P12=${PHOTO_HELPER_P12:-"$ASC/private_keys/developer-id.p12"}
. "$ASC/asc.env"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
A="$T/Photo Skill Helper.app"; B="$A/Contents/MacOS/photokit"

PHOTO_HELPER_COMPILE=1 PHOTO_HELPER_SIGN=- PHOTO_HELPER_P12=/none PHOTO_HELPER_APP="$A" sh "$HERE/photokit.sh" build
for arch in arm64 x86_64; do swiftc -O -target "$arch-apple-macos13.0" "$HERE/photokit.swift" -o "$T/$arch" & done; wait
lipo -create "$T/arm64" "$T/x86_64" -output "$B"
plutil -insert LSMinimumSystemVersion -string 13.0 "$A/Contents/Info.plist"
plutil -insert CFBundleShortVersionString -string "${VERSION:-1.0.0}" "$A/Contents/Info.plist"
plutil -insert CFBundleVersion -string "${VERSION:-1.0.0}" "$A/Contents/Info.plist"

# The hardened runtime, which notarizing requires, blocks Photos without this entitlement.
cat > "$T/entitlements.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>com.apple.security.personal-information.photos-library</key><true/></dict></plist>
P
rcodesign sign --for-notarization --p12-file "$P12" --p12-password-file "$P12.pass" \
  --entitlements-xml-file "$T/entitlements.plist" "$A"
codesign --verify --strict "$A"
# From $ASC, where rcodesign finds private_keys/AuthKey_<id>.p8 by itself.
(cd "$ASC" && rcodesign notary-submit --api-issuer "$ASC_ISSUER_ID" --api-key "$ASC_KEY_ID" --wait --staple "$A")
spctl -a -vv "$A"
mkdir -p "$HERE/../helper"
ditto -c -k --norsrc --keepParent "$A" "$HERE/../helper/photo-skill-helper.zip"
shasum -a 256 < "$HERE/photokit.swift" | cut -d' ' -f1 > "$HERE/../helper/source.sha256"
echo "wrote helper/photo-skill-helper.zip"
