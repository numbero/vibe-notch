#!/bin/bash
# Quick rebuild and launch for development iteration
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
APP_NAME="Vibe Notch.app"

echo "=== Rebuilding Vibe Notch ==="
echo ""

# Kill any running instance
echo "Stopping running instance..."
pkill -f "Vibe Notch" 2>/dev/null || true
sleep 0.5

cd "$PROJECT_DIR"

# Build without code signing (fastest for development)
echo "Building (Debug, no signing)..."
xcodebuild build \
    -scheme ClaudeIsland \
    -configuration Debug \
    CODE_SIGN_IDENTITY="" \
    CODE_SIGNING_REQUIRED=NO \
    2>&1 | tail -5

# Check if build succeeded
if [ $? -ne 0 ]; then
    echo ""
    echo "ERROR: Build failed"
    exit 1
fi

# Find the built app in DerivedData (look for Build/Products/Debug specifically)
DERIVED_DATA_PATH=~/Library/Developer/Xcode/DerivedData
BUILT_APP=$(find "$DERIVED_DATA_PATH" -path "*/ClaudeIsland*/Build/Products/Debug/$APP_NAME" -type d 2>/dev/null | grep -v "Index.noindex" | head -1)

if [ ! -d "$BUILT_APP" ]; then
    echo "ERROR: Could not find built app"
    exit 1
fi

echo ""
echo "=== Launching ==="
echo "App: $BUILT_APP"
echo ""

# Launch the app
open "$BUILT_APP"

echo "Done! App launched."