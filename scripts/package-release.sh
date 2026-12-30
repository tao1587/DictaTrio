#!/usr/bin/env bash
# Build both components together. The input method checks the main app's leaf certificate.
set -euo pipefail
cd "$(dirname "$0")/.."

tag="${1:-}"
build_args=(build)
if [[ -n "$tag" ]]; then
    if [[ ! "$tag" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
        echo 'Expected a release tag such as v1.0.0' >&2
        exit 1
    fi
    build_args=("MARKETING_VERSION=${tag#v}" build)
fi

stage=$(mktemp -d /private/tmp/DictaTrio-release.XXXXXXXX)
keychain="$stage/Build.keychain-db"
cleanup() {
    if [[ -f "$keychain" ]]; then security delete-keychain "$keychain" || true; fi
    rm -rf "$stage"
}
trap cleanup EXIT
xcodebuild -quiet -project DictaTrio.xcodeproj -scheme DictaTrio -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$stage/derived" \
    ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO \
    "${build_args[@]}"
app="$stage/derived/Build/Products/Release/DictaTrio.app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
if [[ -n "$tag" && "v$version" != "$tag" ]]; then exit 1; fi
cp LICENSE "$app/Contents/Resources/LICENSE"

# Use an isolated keychain for this build. Never export a signing key with the archives.
pass=$(/usr/bin/openssl rand -hex 32)
security create-keychain -p "$pass" "$keychain"
security set-keychain-settings -lut 1800 "$keychain"
security unlock-keychain -p "$pass" "$keychain"
if [[ "${DICTATRIO_RUNNER:-}" == github-hosted ]]; then
    # Hosted runners search a provisioned list even when codesign receives --keychain.
    security list-keychains -d user -s "$keychain"
fi
/usr/bin/openssl req -new -newkey rsa:2048 -nodes -x509 -sha256 -days 3650 \
    -subj "/CN=DictaTrio $version" -addext 'basicConstraints=critical,CA:FALSE' \
    -addext 'keyUsage=critical,digitalSignature' -addext 'extendedKeyUsage=critical,codeSigning' \
    -keyout "$stage/key" -out "$stage/cert" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$stage/key" -in "$stage/cert" \
    -out "$stage/identity.p12" -passout stdin <<<"$pass"
security import "$stage/identity.p12" -k "$keychain" -P "$pass" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pass" "$keychain" >/dev/null
security unlock-keychain -p "$pass" "$keychain"
unset pass
signer="DictaTrio $version"
if ! security find-identity -p codesigning "$keychain" | grep -Fq "\"$signer\""; then
    echo 'Temporary keychain did not return a code signing identity.' >&2
    exit 1
fi
codesign -f --timestamp=none --keychain "$keychain" --sign "$signer" \
    --entitlements DictaTrio/DictaTrio.entitlements "$app"
DICTATRIO_SIGN_IDENTITY="$signer" DICTATRIO_KEYCHAIN="$keychain" DICTATRIO_UNIVERSAL=1 \
    DICTATRIO_VERSION="$version" bash scripts/build-input-method.sh
ditto -c -k --norsrc --noextattr --keepParent "$app" dist/DictaTrio.zip

verify_archive() {
    local name="$1" binary="$2" identifier="$3"
    local bundle="$stage/$name/$binary.app"
    ditto -x -k "dist/$name.zip" "$stage/$name"
    codesign --verify --strict --deep --all-architectures -R="identifier \"$identifier\"" "$bundle"
    test "$(plutil -extract CFBundleShortVersionString raw "$bundle/Contents/Info.plist")" = "$version"
    for arch in arm64 x86_64; do
        xcrun lipo "$bundle/Contents/MacOS/$binary" -verify_arch "$arch"
    done
    cmp LICENSE "$bundle/Contents/Resources/LICENSE"
    codesign -d --extract-certificates="$stage/$name/cert" "$bundle"
}
verify_archive DictaTrio DictaTrio com.dotsdev.LiveBuddy
verify_archive DictaTrioVoice LiveBuddyVoice com.dotsdev.inputmethod.LiveBuddyVoice
cmp "$stage/DictaTrio/cert0" "$stage/DictaTrioVoice/cert0"
(cd dist && shasum -a 256 DictaTrio.zip DictaTrioVoice.zip > SHA256SUMS)
echo "Verified DictaTrio and DictaTrio Voice $version (arm64, x86_64)"
