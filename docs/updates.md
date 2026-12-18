# MaXplorer updates

Choose **MaXplorer → Check for Updates…** to check manually. Review the notes, save the disk image and open it after verification. Quit MaXplorer, drag the app to Applications, choose Replace and reopen it. Versions through 1.09 require a manual first upgrade.

Debug builds include **Preview Update Dialog…** for offline review. Both buttons dismiss the preview. The regular check always uses the published manifest.

## Release workflow

Run `bash tests/check-updates.sh` and `python3 tests/check-publisher.py` for offline checks. The publisher test runs the remote shell commands inside a temporary local folder.

After release approval, set the project version to X.YY and use a matching first heading in CHANGELOG.md (`## YYYY-MM-DD — vX.YY`) or export RELEASE_NOTES. Set NOTARY_PROFILE to the local notarytool Keychain profile. SIGN_IDENTITY defaults to Developer ID Application. Set HOMEBREW_TAP_DIR if the tap is outside ../homebrew-tap.

For publication, supply MAXPLORER_SSH_HOST (user@host), MAXPLORER_SSH_PORT (default 22) and MAXPLORER_REMOTE_DIR (relative to the account home, default downloads) in the environment. Use local SSH configuration for identity selection.

Run `scripts/release-and-publish.sh --publish` once to check SSH access, archive, sign, notarize, staple, generate checksums and publish. Omitting --publish still submits to Apple but skips Bluehost and the tap. The publisher verifies both maxplorer-X.YY.dmg and maxplorer.dmg over HTTPS before updating maxplorer-update.json. Review and publish the tap change separately. Keep the original release bytes for retries.

If uploading fails after building, retry with the same files, substituting the actual version for X.YY.

```sh
python3 scripts/publish-macos-update.py --dmg dist/maxplorer-X.YY.dmg --manifest dist/maxplorer-update.json
python3 scripts/update-homebrew-cask.py --manifest dist/maxplorer-update.json --output "$HOMEBREW_TAP_DIR/Casks/maxplorer.rb"
```

Run the second command only after successful publication with HOMEBREW_TAP_DIR set.
