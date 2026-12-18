#!/usr/bin/env bash
# Offline contract check across the release scripts, Homebrew and the Swift updater.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
printf 'fixture' > "$tmp/test.dmg"
printf '## 2026-12-18 — v1.10\n\n- Update support\n\n## Older\n' > "$tmp/notes.md"
python3 scripts/create-macos-update-manifest.py --version 1.10 --dmg "$tmp/test.dmg" \
  --changelog-file "$tmp/notes.md" --output "$tmp/manifest.json"
python3 scripts/update-homebrew-cask.py --manifest "$tmp/manifest.json" --output "$tmp/maxplorer.rb"
ruby -c "$tmp/maxplorer.rb"
grep -q 'version "1.10"' "$tmp/maxplorer.rb"
grep -q "$(shasum -a 256 "$tmp/test.dmg" | cut -d' ' -f1)" "$tmp/maxplorer.rb"
swiftc -module-cache-path "$tmp/modules" MaXplorer/MacAppUpdate.swift tests/UpdateChecks.swift -o "$tmp/check"
"$tmp/check" "$tmp/manifest.json" "$tmp/test.dmg"
