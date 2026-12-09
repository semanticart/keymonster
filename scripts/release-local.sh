#!/bin/bash
# Build, notarize, generate the Sparkle appcast, commit/tag/push, and publish
# a GitHub Release directly from this machine. Passwordless once
# `keymonster-notary` is stored in the Keychain (see RELEASING.md).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-}"
BUILD_NUMBER="${2:-}"
PLIST="Resources/Info.plist"

branch=$(git branch --show-current)
test "$branch" = main || {
    echo "release-local must be run from main (currently on $branch)" >&2
    exit 1
}

echo "$VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || {
    echo "VERSION must look like x.y.z (got '$VERSION'); pass e.g. make release-local VERSION=0.2.44" >&2
    exit 1
}

current=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PLIST")
test "$VERSION" != "$current" || {
    echo "VERSION=$VERSION is already the current version; pass the new one, e.g. make release-local VERSION=0.2.44" >&2
    exit 1
}

! git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null || {
    echo "tag v$VERSION already exists" >&2
    exit 1
}

git diff --quiet "$PLIST" && git diff --cached --quiet "$PLIST" || {
    echo "$PLIST already has uncommitted or staged changes; commit or revert them first" >&2
    exit 1
}

command -v gh >/dev/null || {
    echo "gh CLI not found: brew install gh" >&2
    exit 1
}

security find-identity -v -p codesigning | grep -q "Developer ID Application" || {
    echo "no Developer ID Application signing identity found in keychain" >&2
    exit 1
}

if [ -z "$BUILD_NUMBER" ]; then
    run_num=$(gh run list --workflow=release.yml --limit 1 --json number --jq '.[0].number // 0' 2>/dev/null || echo 0)
    appcast_num=$(
        curl -fsSL "https://github.com/semanticart/keymonster/releases/latest/download/appcast.xml" 2>/dev/null \
        | sed -n 's/.*<sparkle:version>\([0-9]*\)<\/sparkle:version>.*/\1/p' \
        | head -n 1 || true
    )
    appcast_num="${appcast_num:-0}"
    max_num=$(( run_num > appcast_num ? run_num : appcast_num ))
    if [ "$max_num" -le 0 ]; then
        echo "could not determine latest build number from GitHub Actions or appcast; pass BUILD_NUMBER=..." >&2
        exit 1
    fi
    BUILD_NUMBER=$(( max_num + 1 ))
fi

echo "$BUILD_NUMBER" | grep -Eq '^[0-9]+$' && [ "$BUILD_NUMBER" -ge 2 ] || {
    echo "BUILD_NUMBER must be an integer >= 2 (got '$BUILD_NUMBER')" >&2
    exit 1
}

committed=0
cleanup() {
    if [ "$committed" -eq 0 ]; then
        git checkout -- "$PLIST"
    fi
}
trap cleanup EXIT

/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$PLIST"

make dist VERSION="$VERSION"
make notarize VERSION="$VERSION"
make appcast VERSION="$VERSION"

APPCAST=".build/dist/appcast/appcast.xml"
grep -Fq "<sparkle:shortVersionString>${VERSION}</sparkle:shortVersionString>" "$APPCAST"
grep -Fq "<sparkle:version>${BUILD_NUMBER}</sparkle:version>" "$APPCAST"
grep -Fq "KeyMonster-${VERSION}.dmg" "$APPCAST"
grep -Fq 'sparkle:edSignature="' "$APPCAST"

/usr/libexec/PlistBuddy -c "Set :CFBundleVersion 1" "$PLIST"
git commit -m "Release $VERSION" "$PLIST"
committed=1

git tag "v$VERSION"
git push --atomic origin main "v$VERSION"

cp ".build/dist/KeyMonster-$VERSION.dmg" ".build/dist/KeyMonster.dmg"
if gh release view "v$VERSION" >/dev/null 2>&1; then
    gh release upload "v$VERSION" \
        ".build/dist/KeyMonster-$VERSION.dmg" \
        ".build/dist/KeyMonster.dmg" \
        "$APPCAST" \
        --clobber
else
    gh release create "v$VERSION" \
        ".build/dist/KeyMonster-$VERSION.dmg" \
        ".build/dist/KeyMonster.dmg" \
        "$APPCAST" \
        --title "Key Monster v$VERSION" \
        --generate-notes
fi

echo "Published Key Monster v$VERSION (build $BUILD_NUMBER)"
