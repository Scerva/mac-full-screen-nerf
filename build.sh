#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC="$SCRIPT_DIR/GreeNerf"
BUILD="$SCRIPT_DIR/build"
APP="$BUILD/GreeNerf.app"
BUNDLE_ID="com.scerva.GreeNerf"

# ---------------------------------------------------------------------------
# Codesign identity: use a stable ad-hoc-ish local cert so the Accessibility
# permission survives rebuilds.  We create a self-signed cert once and reuse it.
# ---------------------------------------------------------------------------
CERT_NAME="GreeNerf Local Dev"

create_cert_if_needed() {
    if security find-certificate -c "$CERT_NAME" ~/Library/Keychains/login.keychain-db &>/dev/null; then
        echo "Certificate '$CERT_NAME' already exists."
        return
    fi
    echo "Creating self-signed code-signing certificate '$CERT_NAME'..."
    echo "A Keychain password prompt may appear — this is macOS protecting your keychain."

    TMP=$(mktemp -d)
    trap "rm -rf '$TMP'" RETURN

    # Build a certtool config (macOS /usr/bin/certtool, not OpenSSL certtool)
    # We use Python to call the Security framework via ctypes to avoid
    # interactive prompts.  Simpler: generate a p12 with a known password,
    # import with that password explicitly.
    openssl req -x509 -newkey rsa:2048 \
        -keyout "$TMP/key.pem" \
        -out  "$TMP/cert.pem" \
        -days 3650 -nodes \
        -subj "/CN=$CERT_NAME" \
        -addext "extendedKeyUsage=codeSigning" \
        -addext "keyUsage=critical,digitalSignature" 2>/dev/null

    P12_PASS="greenerf-local"
    openssl pkcs12 -export \
        -out     "$TMP/cert.p12" \
        -inkey   "$TMP/key.pem" \
        -in      "$TMP/cert.pem" \
        -passout "pass:$P12_PASS" 2>/dev/null

    security import "$TMP/cert.p12" \
        -k ~/Library/Keychains/login.keychain-db \
        -P "$P12_PASS" \
        -T /usr/bin/codesign \
        -f pkcs12

    security add-trusted-cert \
        -d -r trustAsRoot \
        -k ~/Library/Keychains/login.keychain-db \
        "$TMP/cert.pem" 2>/dev/null || true

    echo "Certificate '$CERT_NAME' created and trusted."
}

# ---------------------------------------------------------------------------
# Build
# ---------------------------------------------------------------------------
echo "==> Cleaning $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "==> Compiling Swift"
swiftc \
    "$SRC/AppDelegate.swift" \
    "$SRC/main.swift" \
    -o "$APP/Contents/MacOS/GreeNerf" \
    -sdk "$(xcrun --show-sdk-path)" \
    -target arm64-apple-macos13.0 \
    -framework Cocoa \
    -framework ApplicationServices \
    -framework ServiceManagement \
    -O

echo "==> Copying Info.plist and icon"
cp "$SRC/Info.plist" "$APP/Contents/Info.plist"
cp "$SRC/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

# ---------------------------------------------------------------------------
# Sign
# ---------------------------------------------------------------------------
create_cert_if_needed

echo "==> Signing"
codesign --force --deep \
    --sign "$CERT_NAME" \
    --identifier "$BUNDLE_ID" \
    --options runtime \
    "$APP"

echo "==> Done: $APP"
echo ""
echo "If this is the first build, open System Settings → Privacy & Security → Accessibility"
echo "and add GreeNerf, then relaunch."
