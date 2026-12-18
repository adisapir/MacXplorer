#!/usr/bin/env bash
# Build locally by default. Only --publish contacts Bluehost and updates the tap.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
  "") publish=no ;;
  --publish) publish=yes ;;
  *) echo "Usage: $0 [--publish]" >&2; exit 2 ;;
esac
[[ $# -le 1 ]] || exit 2

tap="${HOMEBREW_TAP_DIR:-../homebrew-tap}"
: "${NOTARY_PROFILE:?Set NOTARY_PROFILE to the notarytool Keychain profile}"
if [[ "$publish" == yes ]]; then
  [[ -d "$tap/Casks" ]] || { echo "Set HOMEBREW_TAP_DIR to the tap checkout" >&2; exit 1; }
  python3 scripts/publish-macos-update.py --check-connection
fi

CONFIGURATION=Release SIGN=project scripts/build-distribution.sh
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' dist/MaXplorer.app/Contents/Info.plist)
dmg="dist/maxplorer-$version.dmg"
manifest=dist/maxplorer-update.json
notes=(--changelog-file CHANGELOG.md)
if [[ -n "${RELEASE_NOTES:-}" ]]; then
  notes=(--changelog "$RELEASE_NOTES")
fi
python3 scripts/create-macos-update-manifest.py --version "$version" --dmg "$dmg" \
  "${notes[@]}" --output "$manifest"
python3 scripts/update-homebrew-cask.py --manifest "$manifest" --output dist/maxplorer.rb
if [[ "$publish" == yes ]]; then
  python3 scripts/publish-macos-update.py --dmg "$dmg" --manifest "$manifest"
  cp dist/maxplorer.rb "$tap/Casks/maxplorer.rb"
  echo "Review $tap/Casks/maxplorer.rb before publishing the tap."
fi
