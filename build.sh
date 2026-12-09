#!/usr/bin/env bash
#
# DrumAid build helper.
#
#   ./build.sh            compile for the iOS Simulator (sanity check, no signing)
#   ./build.sh test       run the unit tests (beat detector vs ground truth) on a simulator
#   ./build.sh open       regenerate the project and open it in Xcode
#   ./build.sh regen      only regenerate DrumAid.xcodeproj from project.yml
#   ./build.sh team ID [bundle-id]   store your Apple team ID (and optionally a unique bundle id); survives regenerating
#   ./build.sh clean      remove build output
#
set -euo pipefail
cd "$(dirname "$0")"

command -v xcodegen >/dev/null 2>&1 || { echo "xcodegen not found - run ./setup.sh first" >&2; exit 1; }

# signing team + bundle id live in local.xcconfig (see signing.sh)
source ./signing.sh

regen() { ensure_xcconfig; xcodegen generate --spec project.yml; }

case "${1:-build}" in
    regen)
        regen
        ;;
    open)
        regen
        open DrumAid.xcodeproj
        ;;
    test)
        regen
        mkdir -p build
        sim_id="$(xcrun simctl list devices available | grep -m1 -E 'iPhone' | grep -oE '[0-9A-F]{8}-([0-9A-F]{4}-){3}[0-9A-F]{12}' | head -n1 || true)"
        [[ -n "$sim_id" ]] || { echo "No iPhone simulator found. Install one in Xcode > Settings > Components." >&2; exit 1; }
        echo "Running tests on simulator $sim_id ..."
        set +e
        xcodebuild test \
            -project DrumAid.xcodeproj \
            -scheme DrumAid \
            -destination "platform=iOS Simulator,id=$sim_id" \
            -derivedDataPath build \
            CODE_SIGNING_ALLOWED=NO 2>&1 | tee build/test.log | grep -E "BeatAnalyzerTests\]|DrumTranscriberTests\]|error:|Test Case .*(passed|failed)|Executed|TEST (SUCCEEDED|FAILED)"
        status=${PIPESTATUS[0]}
        set -e
        echo "(full log: build/test.log)"
        exit "$status"
        ;;
    team)
        [[ -n "${2:-}" ]] || { echo "Usage: ./build.sh team <TEAM_ID> [bundle-id]" >&2; exit 1; }
        ensure_xcconfig
        set_xcconfig_key DEVELOPMENT_TEAM "$2"
        if [[ -n "${3:-}" ]]; then set_xcconfig_key DRUMAID_BUNDLE_ID "$3"; fi
        echo "local.xcconfig:"
        cat local.xcconfig
        regen
        ;;
    clean)
        rm -rf build
        echo "Removed ./build"
        ;;
    build)
        [[ -d Models/htdemucs.mlmodelc ]] || echo "warning: Models/htdemucs.mlmodelc missing - run ./setup.sh (the app will build but cannot separate)" >&2
        regen
        mkdir -p build
        set +e
        xcodebuild \
            -project DrumAid.xcodeproj \
            -scheme DrumAid \
            -configuration Debug \
            -destination 'generic/platform=iOS Simulator' \
            -derivedDataPath build \
            CODE_SIGNING_ALLOWED=NO \
            build 2>&1 | tee build/xcodebuild.log | grep -E "error:|warning:|BUILD (SUCCEEDED|FAILED)"
        status=${PIPESTATUS[0]}
        set -e
        echo "(full log: build/xcodebuild.log)"
        exit "$status"
        ;;
    *)
        echo "Unknown command '$1'. Use: build | test | open | regen | team | clean" >&2
        exit 1
        ;;
esac
