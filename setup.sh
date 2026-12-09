#!/usr/bin/env bash
#
# DrumAid setup: installs build dependencies, downloads + compiles the
# HTDemucs Core ML model, and generates the Xcode project.
#
# Usage:   ./setup.sh
# Re-run safely at any time; finished steps are skipped.
#
set -euo pipefail
cd "$(dirname "$0")"

MODEL_URL="https://huggingface.co/slaughters85j/htdemucs-coreml/resolve/main/htdemucs.mlpackage.zip"
CACHE_DIR=".cache"
ZIP_PATH="$CACHE_DIR/htdemucs.mlpackage.zip"
UNZIP_DIR="$CACHE_DIR/unzipped"
MODELS_DIR="Models"
COMPILED_MODEL="$MODELS_DIR/htdemucs.mlmodelc"

step() { printf "\n\033[1;34m==> %s\033[0m\n" "$*"; }
ok()   { printf "\033[1;32m    ok:\033[0m %s\n" "$*"; }
warn() { printf "\033[1;33m    warn:\033[0m %s\n" "$*"; }
fail() { printf "\033[1;31m    error:\033[0m %s\n" "$*" >&2; exit 1; }

# ---------------------------------------------------------------- 1. system
step "Checking system"
[[ "$(uname -s)" == "Darwin" ]] || fail "This script must run on macOS."
if [[ "$(uname -m)" != "arm64" ]]; then
    warn "Not an Apple Silicon Mac (uname -m = $(uname -m)); Core ML will be slower."
fi
ok "macOS $(sw_vers -productVersion) on $(uname -m)"

if ! xcodebuild -version >/dev/null 2>&1; then
    fail "Xcode not found. Install Xcode from the App Store, open it once, then run:
       sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
fi
ok "$(xcodebuild -version | tr '\n' ' ')"

if ! xcrun --find coremlcompiler >/dev/null 2>&1; then
    fail "coremlcompiler not found. Make sure full Xcode (not only Command Line Tools) is selected:
       sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
fi
ok "coremlcompiler available"

# ------------------------------------------------------------ 2. homebrew
step "Checking Homebrew"
if ! command -v brew >/dev/null 2>&1; then
    # Apple Silicon default location, in case it is installed but not on PATH
    if [[ -x /opt/homebrew/bin/brew ]]; then
        eval "$(/opt/homebrew/bin/brew shellenv)"
    fi
fi
if ! command -v brew >/dev/null 2>&1; then
    warn "Homebrew is not installed."
    read -r -p "    Install Homebrew now? [y/N] " answer
    if [[ "$answer" =~ ^[Yy]$ ]]; then
        /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
        eval "$(/opt/homebrew/bin/brew shellenv)"
    else
        fail "Homebrew is required (to install XcodeGen). See https://brew.sh"
    fi
fi
ok "$(brew --version | head -n1)"

# ------------------------------------------------------------ 3. xcodegen
step "Checking XcodeGen"
if ! command -v xcodegen >/dev/null 2>&1; then
    brew install xcodegen
fi
ok "XcodeGen $(xcodegen --version 2>/dev/null | head -n1)"

# ---------------------------------------------------------------- 4. model
step "HTDemucs Core ML model"
mkdir -p "$CACHE_DIR" "$MODELS_DIR"

if [[ -d "$COMPILED_MODEL" ]]; then
    ok "Already compiled: $COMPILED_MODEL ($(du -sh "$COMPILED_MODEL" | cut -f1))"
else
    if [[ -f "$ZIP_PATH" ]] && unzip -tq "$ZIP_PATH" >/dev/null 2>&1; then
        ok "Using cached download $ZIP_PATH"
    else
        echo "    Downloading (~300-400 MB) from Hugging Face..."
        curl -L --fail --retry 3 --progress-bar -o "$ZIP_PATH.part" "$MODEL_URL"
        mv "$ZIP_PATH.part" "$ZIP_PATH"
        unzip -tq "$ZIP_PATH" >/dev/null 2>&1 || fail "Downloaded zip is corrupt; delete $ZIP_PATH and retry."
    fi

    echo "    Unzipping..."
    rm -rf "$UNZIP_DIR"
    mkdir -p "$UNZIP_DIR"
    unzip -q -o "$ZIP_PATH" -d "$UNZIP_DIR"

    PACKAGE="$(find "$UNZIP_DIR" -maxdepth 4 -name '*.mlpackage' -type d -not -path '*__MACOSX*' | head -n1)"
    [[ -n "$PACKAGE" ]] || fail "No .mlpackage found inside the zip."
    ok "Found $PACKAGE"

    echo "    Compiling with coremlcompiler (can take a minute)..."
    rm -rf "$MODELS_DIR"/*.mlmodelc
    xcrun coremlcompiler compile "$PACKAGE" "$MODELS_DIR"

    BUILT="$(find "$MODELS_DIR" -maxdepth 1 -name '*.mlmodelc' -type d | head -n1)"
    [[ -n "$BUILT" ]] || fail "Compilation produced no .mlmodelc."
    if [[ "$BUILT" != "$COMPILED_MODEL" ]]; then
        mv "$BUILT" "$COMPILED_MODEL"
    fi
    ok "Compiled model: $COMPILED_MODEL ($(du -sh "$COMPILED_MODEL" | cut -f1))"
fi


# ---------------------------------------------------- 4b. ADTOF drum transcription model
step "ADTOF drum transcription model"
ADTOF_PKG="ModelSources/ADTOF.mlpackage"
ADTOF_COMPILED="$MODELS_DIR/adtof.mlmodelc"
if [[ ! -d "$ADTOF_PKG" ]]; then
    warn "$ADTOF_PKG not found - drum transcription will be unavailable (stems / beats still work)."
else
    if [[ -d "$ADTOF_COMPILED" && "$ADTOF_COMPILED" -nt "$ADTOF_PKG" ]]; then
        ok "Already compiled: $ADTOF_COMPILED"
    else
        tmp_out="$(mktemp -d)"
        xcrun coremlcompiler compile "$ADTOF_PKG" "$tmp_out"
        built="$(find "$tmp_out" -maxdepth 1 -name '*.mlmodelc' -type d | head -n1)"
        [[ -n "$built" ]] || fail "ADTOF compilation produced no .mlmodelc."
        rm -rf "$ADTOF_COMPILED"
        mv "$built" "$ADTOF_COMPILED"
        rm -rf "$tmp_out"
        ok "Compiled: $ADTOF_COMPILED ($(du -sh "$ADTOF_COMPILED" | cut -f1))"
    fi
fi

# --------------------------------------------------------- 5. xcode project
step "Generating Xcode project"
source ./signing.sh
ensure_xcconfig
xcodegen generate --spec project.yml
ok "DrumAid.xcodeproj created"

cat <<'EOF'

All done. Next steps:

  1. open DrumAid.xcodeproj            (or: ./build.sh open)
  2. Pick a destination:
       - an iPhone Simulator            (no signing needed), or
       - "My Mac (Designed for iPhone)" (fast iteration on your M1), or
       - your iPhone (set your Team under Signing & Capabilities first)
  3. Run (Cmd+R), choose an mp3, tap "Separate stems".

Output lands in the app's Documents/Stems/<song>/ folder (visible in the Files app on a device).
EOF
