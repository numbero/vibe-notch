#!/bin/bash
# Build Vibe Notch for local installation
# Creates a DMG that can be installed on your own computer
#
# Usage:
#   ./scripts/build-local.sh          # Build with signing (if certificate available)
#   ./scripts/build-local.sh --unsigned  # Build without signing
#
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
BUILD_DIR="$PROJECT_DIR/build"
RELEASE_DIR="$PROJECT_DIR/releases"

APP_NAME="Vibe Notch"
DMG_NAME="VibeNotch-Local"

# Parse arguments
UNSIGNED_MODE=false
for arg in "$@"; do
    if [ "$arg" = "--unsigned" ]; then
        UNSIGNED_MODE=true
    fi
done

echo "=== Building Vibe Notch for Local Installation ==="
if [ "$UNSIGNED_MODE" = true ]; then
    echo "Mode: Unsigned (no code signing)"
else
    echo "Mode: Signed (with available certificate)"
fi
echo ""

# Clean previous builds
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"
mkdir -p "$RELEASE_DIR"

cd "$PROJECT_DIR"

# ============================================
# Step 1: Build application
# ============================================
echo "=== Step 1: Building Application ==="
echo ""

# Check if create-dmg is available
if ! command -v create-dmg &> /dev/null; then
    echo "Tip: Install create-dmg for better DMG appearance: brew install create-dmg"
fi

if [ "$UNSIGNED_MODE" = true ]; then
    # Build without signing (fastest, for local testing)
    echo "Building unsigned app..."
    xcodebuild build \
        -scheme ClaudeIsland \
        -configuration Release \
        -destination "generic/platform=macOS" \
        CODE_SIGN_IDENTITY="" \
        CODE_SIGNING_REQUIRED=NO \
        CODE_SIGNING_ALLOWED=NO \
        2>&1 | tail -5

    # Find the built app
    APP_PATH=$(find ~/Library/Developer/Xcode/DerivedData \
        -name "Vibe Notch.app" -type d 2>/dev/null | \
        grep -v "Index.noindex" | \
        grep "Build/Products/Release" | head -1)

    if [ ! -d "$APP_PATH" ]; then
        # Fallback to Debug if Release not found
        APP_PATH=$(find ~/Library/Developer/Xcode/DerivedData \
            -name "Vibe Notch.app" -type d 2>/dev/null | \
            grep -v "Index.noindex" | \
            grep "Build/Products/Debug" | head -1)
    fi

    if [ ! -d "$APP_PATH" ]; then
        # Final fallback: any Vibe Notch.app
        APP_PATH=$(find ~/Library/Developer/Xcode/DerivedData \
            -name "Vibe Notch.app" -type d 2>/dev/null | \
            grep -v "Index.noindex" | head -1)
    fi

    if [ ! -d "$APP_PATH" ]; then
        echo "ERROR: Could not find built app"
        echo "Searched in DerivedData for 'Vibe Notch.app'"
        exit 1
    fi

    echo "Found app: $APP_PATH"

    # Copy to build directory
    mkdir -p "$BUILD_DIR/export"
    cp -R "$APP_PATH" "$BUILD_DIR/export/"
    APP_PATH="$BUILD_DIR/export/Vibe Notch.app"

else
    # Build with signing
    # Check for available signing identity
    SIGNING_IDENTITY=$(security find-identity -v -p codesigning | grep -E "(Developer ID|Apple Development)" | head -1 | sed 's/.*"/"/' | tr -d '"')

    if [ -z "$SIGNING_IDENTITY" ]; then
        echo "No signing certificate found. Use --unsigned for unsigned build."
        exit 1
    fi

    echo "Using certificate: $SIGNING_IDENTITY"
    echo ""

    # Archive
    xcodebuild archive \
        -scheme ClaudeIsland \
        -configuration Release \
        -archivePath "$BUILD_DIR/ClaudeIsland.xcarchive" \
        -destination "generic/platform=macOS" \
        ENABLE_HARDENED_RUNTIME=YES \
        CODE_SIGN_STYLE=Automatic \
        2>&1 | tail -5

    # Export
    EXPORT_OPTIONS="$BUILD_DIR/ExportOptions.plist"
    cat > "$EXPORT_OPTIONS" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>developer-id</string>
    <key>destination</key>
    <string>export</string>
    <key>signingStyle</key>
    <string>automatic</string>
</dict>
</plist>
EOF

    echo "Exporting signed app..."
    xcodebuild -exportArchive \
        -archivePath "$BUILD_DIR/ClaudeIsland.xcarchive" \
        -exportPath "$BUILD_DIR/export" \
        -exportOptionsPlist "$EXPORT_OPTIONS" \
        2>&1 | tail -5

    APP_PATH="$BUILD_DIR/export/Vibe Notch.app"
fi

if [ ! -d "$APP_PATH" ]; then
    echo "ERROR: Failed to build app"
    exit 1
fi

echo ""
echo "App built successfully!"

# Get version
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_PATH/Contents/Info.plist" 2>/dev/null || echo "1.0")
BUILD_NUM=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP_PATH/Contents/Info.plist" 2>/dev/null || echo "1")

echo "Version: $VERSION (build $BUILD_NUM)"

# ============================================
# Step 2: Verify/Show signing status
# ============================================
echo ""
echo "=== Step 2: Signing Status ==="
echo ""

if [ "$UNSIGNED_MODE" = true ]; then
    echo "⚠️  App is unsigned"
    echo "   First launch: Right-click app → Open"
else
    codesign -dv --verbose=1 "$APP_PATH" 2>&1 || echo "Could not verify signature"
fi

# ============================================
# Step 3: Create DMG
# ============================================
echo ""
echo "=== Step 3: Creating DMG ==="
echo ""

DMG_PATH="$RELEASE_DIR/$DMG_NAME-$VERSION.dmg"

# Remove existing DMG
rm -f "$DMG_PATH"

# Create DMG
if command -v create-dmg &> /dev/null; then
    echo "Creating DMG with custom layout..."
    create-dmg \
        --volname "Vibe Notch" \
        --window-size 600 400 \
        --icon-size 100 \
        --icon "Vibe Notch.app" 150 200 \
        --app-drop-link 450 200 \
        --hide-extension "Vibe Notch.app" \
        "$DMG_PATH" \
        "$APP_PATH" 2>&1 || {
        echo "create-dmg failed, using hdiutil..."
        hdiutil create -volname "Vibe Notch" \
            -srcfolder "$APP_PATH" \
            -ov -format UDZO \
            "$DMG_PATH"
    }
else
    echo "Creating DMG with hdiutil..."
    hdiutil create -volname "Vibe Notch" \
        -srcfolder "$APP_PATH" \
        -ov -format UDZO \
        "$DMG_PATH"
fi

echo ""
echo "DMG created: $DMG_PATH"

# ============================================
# Step 4: Sign DMG (if signed mode)
# ============================================
if [ "$UNSIGNED_MODE" = false ]; then
    echo ""
    echo "=== Step 4: Signing DMG ==="
    echo ""

    codesign --sign "$SIGNING_IDENTITY" \
        --timestamp \
        "$DMG_PATH" 2>&1 || echo "Could not sign DMG (continuing anyway)"
fi

# ============================================
# Summary
# ============================================
echo ""
echo "=== Build Complete ==="
echo ""
echo "Output: $DMG_PATH"
echo ""
echo "=== Installation Instructions ==="
echo ""
echo "Method 1: Direct install"
echo "  1. Open Finder and navigate to releases folder"
echo "  2. Open the DMG file"
echo "  3. Drag Vibe Notch to Applications folder"
echo ""

if [ "$UNSIGNED_MODE" = true ]; then
    echo "⚠️  First Launch (Unsigned app):"
    echo "  Option A: Right-click Vibe Notch → Open → Open"
    echo "  Option B: System Settings → Privacy & Security → Open Anyway"
else
    echo "First Launch (Signed but not notarized):"
    echo "  Option A: Right-click Vibe Notch → Open → Open"
    echo "  Option B: System Settings → Privacy & Security → Open Anyway"
fi

echo ""
echo "Opening releases folder..."
open "$RELEASE_DIR"