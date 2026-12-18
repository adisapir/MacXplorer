#!/usr/bin/env python3
"""Render the MaXplorer Homebrew cask from published macOS update metadata."""
import argparse
import json
import re
import sys
from pathlib import Path

DOWNLOAD_PREFIX = 'https://doccolabs.com/downloads/maxplorer-'
MANIFEST_URL = 'https://doccolabs.com/downloads/maxplorer-update.json'

CASK_TEMPLATE = '''cask "maxplorer" do
  version "{version}"
  sha256 "{sha256}"

  url "{download_prefix}#{{version}}.dmg"
  name "MaXplorer"
  desc "File manager for local and network storage"
  homepage "https://doccolabs.com/"

  livecheck do
    url "{manifest_url}"
    strategy :json do |json|
      json["version"]
    end
  end

  auto_updates true
  depends_on macos: :tahoe

  app "MaXplorer.app"

  zap trash: "~/Library/Preferences/doccolabs.MaXplorer.plist"
end
'''


def render(manifest):
    version = manifest.get('version', '')
    sha256 = manifest.get('sha256', '')
    url = manifest.get('downloadURL', '')
    if not re.fullmatch(r'[0-9]+\.[0-9]{2}', version):
        raise ValueError(f'invalid version in manifest: {version!r}')
    if not re.fullmatch(r'[0-9a-f]{64}', sha256):
        raise ValueError(f'invalid sha256 in manifest: {sha256!r}')
    expected_url = f'{DOWNLOAD_PREFIX}{version}.dmg'
    if url != expected_url:
        raise ValueError(f'manifest downloadURL {url!r} does not match {expected_url!r}')
    return CASK_TEMPLATE.format(version=version, sha256=sha256,
                                download_prefix=DOWNLOAD_PREFIX, manifest_url=MANIFEST_URL)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest', required=True, type=Path,
                        help='maxplorer-update.json produced by create-macos-update-manifest.py')
    parser.add_argument('--output', required=True, type=Path, action='append',
                        help='Cask file to write; repeat to write several copies')
    parser.add_argument('--check', action='store_true',
                        help='Fail if any output differs from the rendered cask instead of writing it')
    args = parser.parse_args()

    try:
        cask = render(json.loads(args.manifest.read_text(encoding='utf-8')))
    except (OSError, ValueError) as error:
        print(f'error: {error}', file=sys.stderr)
        return 1

    for output in args.output:
        if args.check:
            if not output.is_file() or output.read_text(encoding='utf-8') != cask:
                print(f'error: {output} is out of date', file=sys.stderr)
                return 1
            continue
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(cask, encoding='utf-8')
        print(f'Wrote {output}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
