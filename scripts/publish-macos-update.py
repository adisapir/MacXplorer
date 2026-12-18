#!/usr/bin/env python3
"""Publish a verified macOS DMG and maxplorer-update.json to the configured Bluehost folders."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import time
import uuid
from urllib.request import Request, urlopen

SSH_HOST = os.getenv('MAXPLORER_SSH_HOST')
# Bluehost refuses bursts of new SSH connections, so every command shares one multiplexed connection.
SSH_OPTIONS = ['-p', os.getenv('MAXPLORER_SSH_PORT', '22'), '-o', 'BatchMode=yes',
               '-o', 'ConnectTimeout=15', '-o', 'StrictHostKeyChecking=yes',
               '-o', 'ControlMaster=auto', '-o', f'ControlPath={Path.home() / ".ssh/maxplorer-publish-%C"}',
               '-o', 'ControlPersist=120']
SSH = ['ssh'] + SSH_OPTIONS + [SSH_HOST]
SSH_RETRY_DELAYS = (5, 15, 30, 60)  # Seconds between retries when ssh itself fails (exit 255).
REMOTE_DIR = os.getenv('MAXPLORER_REMOTE_DIR', 'downloads')
PUBLIC_URL = 'https://doccolabs.com/downloads'
MANIFEST_NAME = 'maxplorer-update.json'
MANIFEST_REMOTE_DIR = REMOTE_DIR
MANIFEST_PUBLIC_URL = 'https://doccolabs.com/downloads'
LOCK_STALE_MINUTES = 30  # A publish takes a few minutes; an older lock is left over from a killed run.


def remote(command, stdin=None):
    for delay in SSH_RETRY_DELAYS + (None,):
        if stdin is not None:
            stdin.seek(0)  # A retried upload must resend the whole file.
        try:
            return subprocess.run(SSH + [command], stdin=stdin, check=True,
                                  stdout=subprocess.PIPE, text=True, timeout=900).stdout.strip()
        except subprocess.CalledProcessError as error:
            # 255 is ssh's own failure (refused/dropped connection); other codes come from the remote command.
            if error.returncode != 255 or delay is None:
                raise
            print(f'SSH connection failed; retrying in {delay}s...', file=sys.stderr, flush=True)
            time.sleep(delay)


def close_connection():
    subprocess.run(['ssh'] + SSH_OPTIONS + ['-O', 'exit', SSH_HOST],
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)


def check_connection():
    folders = ' && '.join(f'test -d {shlex.quote(d)} && test -w {shlex.quote(d)}'
                          for d in (REMOTE_DIR, MANIFEST_REMOTE_DIR))
    remote(f'{folders} && command -v sha256sum >/dev/null')


def checksum(path):
    with path.open('rb') as source:
        return stream_checksum(source)


def stream_checksum(source):
    digest = hashlib.sha256()
    for chunk in iter(lambda: source.read(1024 * 1024), b''):
        digest.update(chunk)
    return digest.hexdigest()


def upload(path, destination, expected):
    target = shlex.quote(destination)
    with path.open('rb') as source:
        remote(f'umask 022; cat > {target}', stdin=source)
    actual = remote(f'sha256sum {target}').split()[0]
    if actual != expected:
        raise RuntimeError(f'Remote checksum mismatch for {path.name}')
    remote(f'chmod 644 {target}')


def verify_public(url, expected):
    request = Request(url, headers={'Cache-Control': 'no-cache', 'User-Agent': 'MaXplorer-Release'})
    with urlopen(request, timeout=60) as response:
        if response.status != 200 or not response.url.startswith('https://'):
            raise RuntimeError(f'Unexpected public response for {url}')
        actual = stream_checksum(response)
    if actual != expected:
        raise RuntimeError(f'Public URL does not serve the expected bytes: {url}')


def acquire_lock(lock, token, break_lock=False):
    """Atomically take the publication lock (mkdir), recovering locks left behind by killed runs."""
    attempt = (f'if mkdir {lock} 2>/dev/null; then echo {token} > {lock}/owner && echo acquired; '
               f'elif test -n "$(find {lock} -maxdepth 0 -mmin +{LOCK_STALE_MINUTES})"; then echo stale; '
               f'else echo held; fi')
    state = remote(attempt)
    if state == 'acquired':
        return
    if state == 'held' and not break_lock:
        raise RuntimeError(f'{REMOTE_DIR}/.maxplorer-publish.lock is held by a publication started less than '
                           f'{LOCK_STALE_MINUTES} minutes ago; if no other release is running, retry with --break-lock')
    reason = 'stale' if state == 'stale' else 'forced by --break-lock'
    print(f'Removing leftover {REMOTE_DIR}/.maxplorer-publish.lock ({reason})...', flush=True)
    remote(f'rm -rf {lock}')
    if remote(attempt) != 'acquired':
        raise RuntimeError(f'Could not acquire {REMOTE_DIR}/.maxplorer-publish.lock after removing it')


def release_lock(lock, token):
    # Only the owner removes the lock, so a run that lost its lock never deletes another run's lock.
    remote(f'if test "$(cat {lock}/owner 2>/dev/null)" = {token}; then rm -rf {lock}; fi')


def publish(dmg, manifest_path, replace_existing=False, break_lock=False):
    manifest = json.loads(manifest_path.read_text(encoding='utf-8'))
    version = manifest['version']
    if not re.fullmatch(r'[0-9]+\.[0-9]{2}', version):
        raise ValueError('Manifest version must use X.YY')
    filename = f'maxplorer-{version}.dmg'
    download_url = f'{PUBLIC_URL}/{filename}'
    if manifest['downloadURL'] != download_url:
        raise ValueError(f'Manifest downloadURL must be {download_url}')
    digest = checksum(dmg)
    if manifest['sha256'] != digest:
        raise ValueError('Local DMG does not match the manifest checksum')
    manifest_digest = checksum(manifest_path)
    check_connection()
    lock = shlex.quote(f'{REMOTE_DIR}/.maxplorer-publish.lock')
    token = uuid.uuid4().hex
    # Serialize publication so concurrent releases cannot interleave metadata and artifacts.
    acquire_lock(lock, token, break_lock)
    staged_dmg = f'{REMOTE_DIR}/.{filename}.{token}.upload'
    staged_json = f'{MANIFEST_REMOTE_DIR}/.{MANIFEST_NAME}.{token}.upload'
    final_dmg = shlex.quote(f'{REMOTE_DIR}/{filename}')
    final_json = shlex.quote(f'{MANIFEST_REMOTE_DIR}/{MANIFEST_NAME}')
    try:
        existing = remote(f'if test -e {final_dmg}; then sha256sum {final_dmg}; fi')
        if existing:
            if existing.split()[0] != digest:
                if not replace_existing:
                    raise RuntimeError(f'Refusing to overwrite an existing version with different bytes: {filename}')
                print(f'Replacing {filename}...', flush=True)
                upload(dmg, staged_dmg, digest)
                remote(f'mv -f {shlex.quote(staged_dmg)} {final_dmg}')
            else:
                print(f'Reusing matching {filename}', flush=True)
        else:
            print(f'Uploading {filename}...', flush=True)
            upload(dmg, staged_dmg, digest)
            remote(f'mv {shlex.quote(staged_dmg)} {final_dmg}')
        # Never advertise an update until its actual public download has been verified.
        verify_public(download_url, digest)
        # Keep the original website download link current as well.
        alias = f'{REMOTE_DIR}/maxplorer.dmg'
        remote(f'cp {final_dmg} {staged_dmg} && mv -f {staged_dmg} {alias}')
        verify_public(f'{PUBLIC_URL}/maxplorer.dmg', digest)
        upload(manifest_path, staged_json, manifest_digest)
        remote(f'mv -f {shlex.quote(staged_json)} {final_json}')
        verify_public(f'{MANIFEST_PUBLIC_URL}/{MANIFEST_NAME}', manifest_digest)
        print(f'Published {MANIFEST_PUBLIC_URL}/{MANIFEST_NAME}', flush=True)
    finally:
        try:
            remote(f'rm -f {shlex.quote(staged_dmg)} {shlex.quote(staged_json)}')
            release_lock(lock, token)
        except (subprocess.SubprocessError, OSError) as error:
            print(f'Warning: upload cleanup failed; inspect {REMOTE_DIR}/.maxplorer-publish.lock: {error}', file=sys.stderr)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check-connection', action='store_true')
    parser.add_argument('--dmg', type=Path)
    parser.add_argument('--manifest', type=Path)
    parser.add_argument('--replace-existing', action='store_true',
                        help='replace different DMG bytes already published for this version')
    parser.add_argument('--break-lock', action='store_true',
                        help='remove an existing publication lock even if it is recent')
    args = parser.parse_args()
    if not SSH_HOST or SSH_HOST.startswith('-'):
        parser.error('Set MAXPLORER_SSH_HOST to the release SSH destination')
    if not re.fullmatch(r'[A-Za-z0-9_-]+(?:/[A-Za-z0-9_-]+)*', REMOTE_DIR):
        parser.error('Expected a relative downloads directory')
    try:
        if args.check_connection:
            check_connection()
            print('Bluehost upload destination is reachable and writable.')
        else:
            if not args.dmg or not args.manifest:
                parser.error('--dmg and --manifest are required for publication')
            publish(args.dmg, args.manifest, replace_existing=args.replace_existing,
                    break_lock=args.break_lock)
    except (OSError, ValueError, KeyError, RuntimeError, subprocess.SubprocessError) as error:
        parser.exit(1, f'Website publication failed: {error}\n')
    finally:
        if args.check_connection or (args.dmg and args.manifest):
            close_connection()


if __name__ == '__main__':
    main()
