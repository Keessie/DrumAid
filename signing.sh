#!/usr/bin/env bash
# Sourced by setup.sh and build.sh. Keeps your Apple signing team and the bundle id in local.xcconfig, which the
# generated Xcode project reads, so regenerating the project never loses them.
#
#   - if local.xcconfig has no team yet, the team you picked in Xcode (stored in the existing project) is copied over
#   - ./build.sh team <TEAM_ID> [bundle-id] sets them explicitly

XCCONFIG="local.xcconfig"

set_xcconfig_key() {      # set_xcconfig_key KEY VALUE
    local key="$1" value="$2"
    touch "$XCCONFIG"
    grep -v "^${key}[[:space:]]*=" "$XCCONFIG" > "$XCCONFIG.tmp" || true
    printf '%s = %s\n' "$key" "$value" >> "$XCCONFIG.tmp"
    mv "$XCCONFIG.tmp" "$XCCONFIG"
}

team_from_project() {
    [[ -f DrumAid.xcodeproj/project.pbxproj ]] || return 0
    { grep -hoE 'DEVELOPMENT_TEAM = [A-Z0-9]+' DrumAid.xcodeproj/project.pbxproj || true; } \
        | awk '{print $3}' | sort | uniq -c | sort -rn | head -n1 | awk '{print $2}' || true
}

ensure_xcconfig() {
    [[ -f "$XCCONFIG" ]] || printf '// Local, untracked build settings (signing team, bundle id)\n' > "$XCCONFIG"
    if ! grep -q '^DEVELOPMENT_TEAM[[:space:]]*=' "$XCCONFIG"; then
        local team
        team="$(team_from_project)"
        if [[ -n "$team" ]]; then
            set_xcconfig_key DEVELOPMENT_TEAM "$team"
            echo "Kept signing team $team (taken from the existing Xcode project) in $XCCONFIG"
        else
            echo "note: no signing team stored yet. Run ./build.sh team <TEAM_ID>, or pick the team in Xcode and then ./build.sh regen"
        fi
    fi
    if ! grep -q '^DRUMAID_BUNDLE_ID[[:space:]]*=' "$XCCONFIG"; then
        set_xcconfig_key DRUMAID_BUNDLE_ID com.example.drumaid
    fi
}
