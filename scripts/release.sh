#!/bin/sh
# Publishes a Kipimo release.
#   scripts/release.sh 1.0.0 "What changed"
# Sets the version in Support/Info.plist, checks the meters (selftest), builds, zips the app, commits and tags vVERSION,
# pushes, and creates the GitHub release with Kipimo.zip attached. The app is signed with "Kilele Local Signing" when
# that identity exists (keeps permissions across local rebuilds); for everyone else it counts as unsigned.
set -e
cd "$(dirname "$0")/.."
VERSION=${1:?usage: scripts/release.sh VERSION [notes]}
NOTES=${2:-"Kipimo $VERSION"}
[ -z "$(git status --porcelain)" ] || { echo "Commit or stash your changes first"; exit 1; }
BUILD=$(( $(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" Support/Info.plist) + 1 ))
/usr/libexec/PlistBuddy -c "Set CFBundleShortVersionString $VERSION" -c "Set CFBundleVersion $BUILD" Support/Info.plist
swift build -c release --product kipimo
.build/release/kipimo selftest
scripts/build.sh
rm -f build/Kipimo.zip
ditto -c -k --keepParent build/Kipimo.app build/Kipimo.zip
git commit -qm "Release $VERSION" Support/Info.plist
git tag "v$VERSION"
git push -q origin main "v$VERSION"
gh release create "v$VERSION" build/Kipimo.zip --title "Kipimo $VERSION" --notes "$NOTES"
