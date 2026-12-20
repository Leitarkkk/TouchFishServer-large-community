"""Exercise the release CLI on real, disposable Git objects, never on the caller's index."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import zipfile

import pytest


TOOL = Path(__file__).resolve().parents[1] / 'tools/release_bundle.py'
VERSION = '5.0.0-rc.1'
PREFIX = f'touchfish-{VERSION}-internal'


def git(repo, *args):
    return subprocess.check_output(['git', *args], cwd=repo, text=True).strip()


def commit(repo):
    git(repo, 'add', '-A')
    git(repo, '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid',
        'commit', '--no-gpg-sign', '-qm', 'fixture')


def cli(repo, *args):
    return subprocess.run([sys.executable, str(TOOL), *args], cwd=repo,
                          capture_output=True, text=True, timeout=20)


@pytest.fixture
def repo(tmp_path, monkeypatch):
    # Even inside a Git hook, fixture commits must never target the enclosing repo.
    for key in list(os.environ):
        if key.startswith('GIT_'):
            monkeypatch.delenv(key)
    monkeypatch.setenv('GIT_CONFIG_GLOBAL', os.devnull)
    monkeypatch.setenv('GIT_CONFIG_NOSYSTEM', '1')
    work = tmp_path / 'repo'
    work.mkdir()
    git(work, 'init', '-q')
    for name in ('main.py', 'web.py', 'requirements.txt', 'db/tool.py', 'gateway/edge_gateway.mjs',
                 'docs/api/directory-v1.json', 'requirements-moderation.txt',
                 'client/lib/main.dart', 'client/pubspec.lock', 'client/CLA.md', 'client/LICENSE',
                 'client/.github/workflows/build.yml', 'client/android/app/src/main/res/icon.png',
                 'client/CONTRIBUTING.md', 'client/assets/font/LICENSE.txt', 'tools/release_bundle.py',
                 'docs/release/README.md', 'docs/release/operations.md', 'docs/release/commercial.md',
                 'docs/release/contracts.md', 'docs/api/info.md', 'tests/test_release_bundle.py'):
        path = work / name
        path.parent.mkdir(exist_ok=True, parents=True)
        path.write_text(f'fixture: {name}\n', encoding='utf-8')
    (work / 'docs/release/VERSION').write_text(VERSION + '\n')
    (work / 'client/pubspec.yaml').write_text('version: 0.6.0+53\n')
    (work / 'CHANGELOG.md').write_text(f'# Changes\n\n## [{VERSION}]\n\nClient `0.6.0+53`\n')
    commit(work)
    return work


def build(repo, directory='out'):
    target = repo.parent / directory
    result = cli(repo, 'build', '--output', target)
    assert result.returncode == 0, result.stderr
    return target / (PREFIX + '.zip')


def test_reproducible_snapshot_of_committed_source_and_docs_only(repo):
    (repo / 'config.json').write_text('private')
    (repo / 'client/lib/untracked.dart').write_text('not reviewed')
    bundle = build(repo)
    assert build(repo, 'again').read_bytes() == bundle.read_bytes()
    digest = hashlib.sha256(bundle.read_bytes()).hexdigest()
    assert bundle.with_suffix('.zip.sha256').read_text() == f'{digest}  {bundle.name}\n'
    with zipfile.ZipFile(bundle) as archive:
        manifest = json.loads(archive.read(f'{PREFIX}/MANIFEST.json'))
        assert manifest['commit'] == git(repo, 'rev-parse', 'HEAD')
        assert manifest['version'] == VERSION
        assert manifest['client_version'] == '0.6.0+53'
        assert manifest['internal_only'] is True
        names = git(repo, 'ls-files').splitlines()
        assert sorted(manifest['files']) == names
        assert sorted(archive.namelist()) == sorted(f'{PREFIX}/{n}' for n in names + ['MANIFEST.json'])
        for name in names:
            data = archive.read(f'{PREFIX}/{name}')
            assert manifest['files'][name] == hashlib.sha256(data).hexdigest()
            assert data == (repo / name).read_bytes()


def test_verify_offline_with_sidecar_and_optional_trusted_hash(repo):
    bundle = build(repo)
    digest = hashlib.sha256(bundle.read_bytes()).hexdigest()
    result = cli(bundle.parent, 'verify', bundle, '--sha256', digest)
    assert result.returncode == 0, result.stderr
    assert digest in result.stdout and git(repo, 'rev-parse', 'HEAD') in result.stdout
    assert cli(bundle.parent, 'verify', bundle, '--sha256', '0' * 64).returncode != 0
    sidecar = bundle.with_suffix('.zip.sha256')
    sidecar.write_text(f'{digest}  wrong.zip\n')
    assert cli(bundle.parent, 'verify', bundle).returncode != 0
    sidecar.unlink()
    assert cli(bundle.parent, 'verify', bundle).returncode != 0


@pytest.mark.parametrize('change', ['edit', 'drop', 'extra', 'link', 'corrupt'])
def test_verify_rejects_tampering_even_with_recomputed_sidecar(repo, change):
    bundle = build(repo)
    with zipfile.ZipFile(bundle) as original:
        entries = [(info, original.read(info)) for info in original.infolist()]
    with zipfile.ZipFile(bundle, 'w') as output:
        for info, data in entries:
            if info.filename == f'{PREFIX}/main.py':
                if change == 'drop':
                    continue
                if change == 'edit':
                    data += b'changed source'
                if change == 'link':
                    info.external_attr = 0o120777 << 16
            output.writestr(info, data)
        if change == 'extra':
            output.writestr('../extra', b'unlisted')
    if change == 'corrupt':
        bundle.write_bytes(bundle.read_bytes()[:-15])
    digest = hashlib.sha256(bundle.read_bytes()).hexdigest()
    bundle.with_suffix('.zip.sha256').write_text(f'{digest}  {bundle.name}\n')
    result = cli(bundle.parent, 'verify', bundle)
    assert result.returncode != 0 and 'error:' in result.stderr
    assert 'Traceback' not in result.stderr


def test_preflight_blocks_missing_server_rights_not_internal_review(repo):
    result = cli(repo, 'preflight')
    assert result.returncode != 0 and 'BLOCKED' in result.stderr and 'server' in result.stderr
    assert build(repo).is_file()
    (repo / 'LICENSE').write_text('Fixture, not an actual license')
    commit(repo)
    result = cli(repo, 'preflight')
    assert result.returncode == 0 and 'manual' in result.stdout


@pytest.mark.parametrize(('name', 'replacement'), [
    ('docs/release/VERSION', '05.0.0\n'),
    ('docs/release/VERSION', '5.0.0-rc.01\n'),
    ('docs/release/VERSION', '5.0.0\n'),
    ('client/pubspec.yaml', 'version: 1.0.0+1\n'),
    ('client/pubspec.yaml', 'version: bad\n'),
    ('CHANGELOG.md', f'## [9.9.9]\n## [{VERSION}]\n`0.6.0+53`\n'),
    ('docs/release/contracts.md', None),
    ('client/LICENSE', ''),
    ('docs/api/directory-v1.json', None),
    ('requirements-moderation.txt', ''),
])
def test_build_requires_matching_version_changelog_and_release_materials(repo, name, replacement):
    if replacement is None:
        (repo / name).unlink()
    else:
        (repo / name).write_text(replacement)
    commit(repo)
    result = cli(repo, 'build')
    assert result.returncode != 0 and 'error:' in result.stderr and 'Traceback' not in result.stderr
    assert not (repo / 'dist').exists()


@pytest.mark.parametrize('staged', [True, False])
def test_refuse_dirty_tracked_tree(repo, staged):
    (repo / 'main.py').write_text('untested')
    if staged:
        git(repo, 'add', 'main.py')
    result = cli(repo, 'build')
    assert result.returncode != 0 and 'dirty' in result.stderr


@pytest.mark.parametrize('name', [
    'config.json', 'res/1234/settings.py', '.env.local', 'client/android/key.properties',
    'client/android/release.jks', 'secret/notes.md', 'users.sqlite3', 'backup.zip',
    'logs/export.txt', 'client/lib/Config.PEM', r'client\lib\..\bad.py',
    'main.PY', 'NUL.py', 'client/.env.py', 'docs/release/MANIFEST.json',
    'config.yaml', 'docs/server_config.yml', 'client/android/local.properties',
    'docs/api/other.json', 'private/requirements-moderation.txt',
])
def test_unsafe_tracked_name_blocks_build_instead_of_silently_omitting(repo, name):
    target = repo / name
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text('fixture')
    commit(repo)
    result = cli(repo, 'build')
    assert result.returncode != 0 and 'unsafe' in result.stderr
    assert not (repo / 'dist').exists()


def test_link_is_not_followed_or_distributed(repo):
    (repo / 'link.py').symlink_to('../private')
    commit(repo)
    result = cli(repo, 'build')
    assert result.returncode != 0 and 'regular file' in result.stderr


def test_disguised_private_key_blocks_without_echoing_data(repo):
    (repo / 'docs/release/example.md').write_text('-----BEGIN ' + 'PRIVATE KEY-----\nredaction-test')
    commit(repo)
    result = cli(repo, 'build')
    assert result.returncode != 0 and 'private' in result.stderr
    assert 'redaction-test' not in result.stderr and not (repo / 'dist').exists()


def test_existing_sidecar_never_overwritten_and_failed_build_leaves_no_zip(repo):
    sidecar = repo.parent / (PREFIX + '.zip.sha256')
    sidecar.write_text('previous')
    result = cli(repo, 'build', '--output', repo.parent)
    assert result.returncode != 0 and sidecar.read_text() == 'previous'
    assert not sidecar.with_suffix('').exists()


def test_local_git_replacements_do_not_change_commit_payload(repo):
    name = 'main.py'
    old = git(repo, 'rev-parse', f'HEAD:{name}')
    replacement = git(repo, 'rev-parse', 'HEAD:web.py')
    git(repo, 'replace', old, replacement)
    with zipfile.ZipFile(build(repo)) as archive:
        assert archive.read(f'{PREFIX}/{name}') == (repo / name).read_bytes()


def test_source_content_cannot_embed_literal_service_credentials(repo):
    (repo / 'provider.py').write_text('API_KEY = ' + repr('sensitive-example-value'))
    commit(repo)
    result = cli(repo, 'build')
    assert result.returncode != 0 and 'credential' in result.stderr
    assert 'sensitive-example-value' not in result.stderr
