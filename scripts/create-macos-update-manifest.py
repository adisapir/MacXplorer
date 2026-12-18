#!/usr/bin/env python3
"""Create publishable macOS update metadata from a final notarized DMG."""
import argparse
import datetime
import hashlib
import json
from pathlib import Path
import re


def sha256_digest(path):
    digest = hashlib.sha256()
    with path.open('rb') as file:
        for chunk in iter(lambda: file.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--version', required=True)
    parser.add_argument('--dmg', required=True, type=Path)
    notes = parser.add_mutually_exclusive_group(required=True)
    notes.add_argument('--changelog', help='Short, user-facing release description')
    notes.add_argument('--changelog-file', type=Path, help='Read the first release section; its version must match')
    parser.add_argument('--release-date')
    parser.add_argument('--output', required=True, type=Path)
    args = parser.parse_args()
    if not re.fullmatch(r'[0-9]+\.[0-9]{2}', args.version):
        parser.error('Use X.YY')
    if args.changelog_file:
        text = args.changelog_file.read_text(encoding='utf-8')
        section = re.search(r'^## ([^\n]+)\n(.*?)(?=^## |\Z)', text, re.M | re.S)
        header = re.fullmatch(r'(\d{4}-\d{2}-\d{2})\s+—\s+v([0-9.]+)', section[1]) if section else None
        if not header or header[2] != args.version:
            parser.error('First changelog release heading must match --version: ## YYYY-MM-DD — vX.YY')
        args.changelog = section[2].strip()
        args.release_date = args.release_date or header[1]
    args.release_date = args.release_date or datetime.date.today().isoformat()
    try:
        date = datetime.date.fromisoformat(args.release_date)
    except ValueError:
        parser.error('--release-date must be YYYY-MM-DD')
    if date.isoformat() != args.release_date or not args.changelog.strip():
        parser.error('Provide a YYYY-MM-DD date and a nonempty changelog')
    if args.output.resolve() == args.dmg.resolve():
        parser.error('--output must not overwrite the DMG')
    checksum = sha256_digest(args.dmg)
    result = dict(version=args.version, downloadURL=f'https://doccolabs.com/downloads/maxplorer-{args.version}.dmg',
                  releaseDate=args.release_date, changelog=args.changelog, sha256=checksum)
    encoded = json.dumps(result, indent=2, ensure_ascii=False) + '\n'
    if len(encoded.encode('utf-8')) > 65_536:
        parser.error('Metadata must fit within 64 KiB; shorten the changelog')
    args.output.write_text(encoded, encoding='utf-8')
    print(args.output)


if __name__ == '__main__':
    main()
