#!/usr/bin/env bash
set -euo pipefail

# === Configuration ===
APP_NAME="mdview"
BUNDLE_ID="com.memfrag.mdview"
INSTALL_LOCATION="/usr/local/bin"
KEYCHAIN_PROFILE="notary"

DEVELOPER_ID_APP="Developer ID Application: Apparata AB (DR5YAK7GKS)"
DEVELOPER_ID_INSTALLER="Developer ID Installer: Apparata AB (DR5YAK7GKS)"

# === Derived paths ===
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$PROJECT_ROOT/.build/apple/Products/Release"
BINARY="$BUILD_DIR/$APP_NAME"
STAGING_DIR="$(mktemp -d)"
COMPONENT_PKG="$(mktemp -u).pkg"

# === Cleanup on exit ===
cleanup() {
    rm -rf "$STAGING_DIR"
    rm -f "$COMPONENT_PKG"
}
trap cleanup EXIT

# === Step 1: Derive version from git tag ===
cd "$PROJECT_ROOT"
VERSION="$(git describe --tags 2>/dev/null | sed 's/^v//' || echo "1.0")"
FINAL_PKG="$PROJECT_ROOT/${APP_NAME}-${VERSION}.pkg"

echo "==> Version: $VERSION"

# === Step 2: Build universal release binary ===
echo "==> Building universal binary..."
swift build -c release --arch arm64 --arch x86_64

# === Step 3: Code sign with hardened runtime ===
echo "==> Code signing..."
codesign --force --sign "$DEVELOPER_ID_APP" --options runtime --timestamp "$BINARY"

# === Step 4: Package into signed .pkg ===
echo "==> Packaging..."
mkdir -p "$STAGING_DIR$INSTALL_LOCATION"
cp "$BINARY" "$STAGING_DIR$INSTALL_LOCATION/"

pkgbuild \
    --root "$STAGING_DIR" \
    --identifier "$BUNDLE_ID" \
    --version "$VERSION" \
    --install-location / \
    "$COMPONENT_PKG"

productbuild \
    --sign "$DEVELOPER_ID_INSTALLER" \
    --package "$COMPONENT_PKG" \
    "$FINAL_PKG"

# === Step 5: Notarize ===
echo "==> Notarizing (this may take a few minutes)..."
xcrun notarytool submit "$FINAL_PKG" \
    --keychain-profile "$KEYCHAIN_PROFILE" \
    --wait

# === Step 6: Staple ===
echo "==> Stapling..."
xcrun stapler staple "$FINAL_PKG"

# === Step 7: Verify ===
echo "==> Verifying..."
spctl --assess --verbose --type install "$FINAL_PKG"

# === Done ===
echo ""
echo "Done! Notarized package: $FINAL_PKG"
