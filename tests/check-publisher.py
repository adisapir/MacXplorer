"""Exercise the Bluehost shell commands in a disposable local downloads folder."""
from pathlib import Path
import os
import runpy
import subprocess
import tempfile

os.environ['MAXPLORER_REMOTE_DIR'] = 'downloads'
publisher = runpy.run_path(str(Path(__file__).resolve().parents[1] / 'scripts/publish-macos-update.py'))
publish = publisher['publish']

with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    downloads = root / 'downloads'
    downloads.mkdir(parents=True)
    dmg = root / 'test.dmg'
    dmg.write_bytes(b'fixture')
    manifest = root / 'maxplorer-update.json'
    subprocess.run(['python3', str(Path(__file__).resolve().parents[1] / 'scripts/create-macos-update-manifest.py'),
                    '--version', '1.10', '--dmg', dmg, '--changelog', 'Test', '--output', manifest], check=True)
    other = downloads / 'other-app-update.json'
    other.write_bytes(b'unchanged')

    def remote(command, stdin=None):
        return subprocess.check_output(command, shell=True, cwd=root, stdin=stdin, text=True).strip()

    def verify_public(url, expected):
        assert publisher['checksum'](downloads / Path(url).name) == expected

    publish.__globals__.update(remote=remote, verify_public=verify_public)
    publish(dmg, manifest)
    publish(dmg, manifest)
    assert other.read_bytes() == b'unchanged'
    assert not list(downloads.glob('.*'))
    (downloads / 'maxplorer-1.10.dmg').write_bytes(b'conflict')
    try:
        publish(dmg, manifest)
    except RuntimeError as error:
        assert 'Refusing to overwrite' in str(error)
    else:
        raise AssertionError('Expected version conflict')
    print('Local publisher checks passed')
