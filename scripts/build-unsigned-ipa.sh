#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
DERIVED_DATA_DIR="$BUILD_DIR/DerivedData"
APP_BUNDLE="$DERIVED_DATA_DIR/Build/Products/Release-iphoneos/Pocketshell.app"
PAYLOAD_DIR="$BUILD_DIR/Payload"
IPA_PATH="$BUILD_DIR/Pocketshell.ipa"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "error: xcodegen is required but not installed (brew install xcodegen)" >&2
  exit 1
fi

echo "==> Generating Pocketshell.xcodeproj via XcodeGen"
(
  cd "$ROOT_DIR"
  xcodegen generate
)

echo "==> Building unsigned Release-iphoneos app bundle"
xcodebuild build \
  -project "$ROOT_DIR/Pocketshell.xcodeproj" \
  -scheme Pocketshell \
  -sdk iphoneos \
  -configuration Release \
  -skipPackagePluginValidation \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  -derivedDataPath "$DERIVED_DATA_DIR"

if [[ ! -d "$APP_BUNDLE" ]]; then
  echo "error: expected built app bundle not found at: $APP_BUNDLE" >&2
  exit 1
fi

echo "==> Packaging Payload/Pocketshell.app into $IPA_PATH"
rm -rf "$PAYLOAD_DIR" "$IPA_PATH"
mkdir -p "$PAYLOAD_DIR"
cp -R "$APP_BUNDLE" "$PAYLOAD_DIR/Pocketshell.app"

(
  cd "$BUILD_DIR"
  zip -qry "$IPA_PATH" Payload
)

if [[ ! -f "$IPA_PATH" ]]; then
  echo "error: failed to produce unsigned IPA at: $IPA_PATH" >&2
  exit 1
fi

echo "==> Built unsigned LiveContainer IPA: $IPA_PATH ($(du -h "$IPA_PATH" | awk '{print $1}'))"
