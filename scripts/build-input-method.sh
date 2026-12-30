#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
identity="${DICTATRIO_SIGN_IDENTITY:-${LIVEBUDDY_SIGN_IDENTITY:-LiveBuddy Local Code Signing}}"
stage="$(mktemp -d /private/tmp/LiveBuddyVoice.XXXXXX)"
trap 'rm -rf "$stage"' EXIT
app="$stage/LiveBuddyVoice.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" dist
cp VoiceInputMethod/Info.plist "$app/Contents/"
shared=(-parse-as-library -target "$(uname -m)-apple-macosx14.6" -default-isolation MainActor -O DictaTrio/Services/VoiceInputBridge.swift)
xcrun swiftc "${shared[@]}" VoiceInputMethod/VoiceInput.swift -o "$app/Contents/MacOS/LiveBuddyVoice"
xcrun swiftc "${shared[@]}" DictaTrio/Services/VoiceInputSource.swift VoiceInputMethod/Setup.swift -o "$stage/setup"
"$stage/setup" icon "$app/Contents/Resources/Microphone.tiff"
codesign -f --options runtime --sign "$identity" "$app"
codesign --verify --deep --strict "$app"
ditto -c -k --norsrc --noextattr --keepParent "$app" "$stage/DictaTrioVoice.zip"
cp "$stage/DictaTrioVoice.zip" dist/DictaTrioVoice.zip
ditto -x -k dist/DictaTrioVoice.zip "$stage/readback"
codesign --verify --deep --strict "$stage/readback/LiveBuddyVoice.app"
echo 'Verified dist/DictaTrioVoice.zip'
if [[ "${1:-}" == --install ]]; then
    dir="$HOME/Library/Input Methods"
    target="$dir/LiveBuddyVoice.app"
    mkdir -p "$dir"
    if [[ -e "$target" ]]; then
        codesign --verify --strict -R='identifier "com.dotsdev.inputmethod.LiveBuddyVoice"' "$target"
        if pgrep -f "^$target/Contents/MacOS/LiveBuddyVoice( |$)" >/dev/null; then
            if "$stage/setup" status | grep -q 'selected: true'; then
                echo 'Switch away from DictaTrio Voice before updating it.' >&2
                exit 1
            fi
            pkill -TERM -f "^$target/Contents/MacOS/LiveBuddyVoice( |$)"
        fi
        mv "$target" "$stage/previous.app"
    fi
    if ! ditto --norsrc --noextattr "$app" "$target" || ! codesign --verify --deep --strict "$target"; then
        if [[ -e "$target" ]]; then mv "$target" "$stage/failed.app"; fi
        if [[ -e "$stage/previous.app" ]]; then mv "$stage/previous.app" "$target"; fi
        exit 1
    fi
    "$stage/setup" enable
fi
