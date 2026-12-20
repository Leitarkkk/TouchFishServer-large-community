"""Build an internal TouchFish source snapshot from HEAD, without checkout filters."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys
import zipfile


VERSION_FILE = 'docs/release/VERSION'
MAX_BYTES = 64 * 1024 * 1024
REQUIRED = (
    VERSION_FILE, 'CHANGELOG.md', 'main.py', 'web.py', 'requirements.txt', 'db/tool.py',
    'docs/api/directory-v1.json', 'requirements-moderation.txt',
    'gateway/edge_gateway.mjs', 'client/lib/main.dart', 'client/pubspec.yaml', 'client/pubspec.lock',
    'client/LICENSE', 'client/CONTRIBUTING.md', 'client/CLA.md', 'client/assets/font/LICENSE.txt',
    'docs/api/info.md', 'docs/release/README.md', 'docs/release/operations.md',
    'docs/release/commercial.md', 'docs/release/contracts.md',
    'tools/release_bundle.py', 'tests/test_release_bundle.py',
)
NUMBER = r'(?:0|[1-9][0-9]*)'
CORE = rf'{NUMBER}\.{NUMBER}\.{NUMBER}'
SOURCE_SUFFIXES = set('''
    .py .md .mjs .js .css .html .sh .ps1 .iss .isl .dart .arb .kt .kts .xml
    .xcconfig .h .plist .swift .entitlements .cc .cpp .xcworkspacedata .pbxproj .xcsettings
    .xcscheme .storyboard .cmake .xib .rc .manifest .png .ico .svg .ttf
'''.split())
SOURCE_NAMES = {
    '.gitignore', '.metadata', 'LICENSE', 'COPYING', 'PKGBUILD', 'Podfile', 'Podfile.lock',
    'pubspec.lock', 'requirements.txt', 'CMakeLists.txt', 'LICENSE.txt',
}
SPECIAL_FILES = {
    VERSION_FILE, 'client/web/manifest.json', 'client/.devin/wiki.json',
    'docs/api/directory-v1.json', 'requirements-moderation.txt',
    'client/android/gradle.properties', 'client/android/gradle/wrapper/gradle-wrapper.properties',
    'client/android/key.properties.example', 'client/analysis_options.yaml', 'client/l10n.yaml',
    'client/devtools_options.yaml', 'client/pubspec.yaml', 'client/tool/licenses_gen/pubspec.yaml',
}
RESERVED = re.compile(r'(?:con|prn|aux|nul|com[0-9]|lpt[0-9])(?:\.|$)', re.I)
PRIVATE = re.compile(rb'-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----')
CREDENTIAL = re.compile(
    rb'''(?i)\b(?:api[_-]?key|client[_-]?secret|access[_-]?key(?:[_-]?id)?|secret[_-]?key|'''
    rb'''aws_secret_access_key|db_password|email_password|oss2_authkey)["']?\s*[:=]\s*["'][^"'\r\n]{12,}["']'''
)


def check_name(name):
    path = PurePosixPath(name)
    parts = name.split('/')
    for part in parts:
        if (not re.fullmatch(r'[\w.+@-]+', part) or part.endswith('.') or RESERVED.match(part)
                or (part.startswith('.') and part not in {'.github', '.devin', '.gitignore', '.metadata'})
                or part.lower() in {'build', 'dist', '__pycache__'}
                or part.lower().split('.')[0] in {'secret', 'secrets', 'credentials', 'logs', 'uploads',
                                                  'backup', 'backups'}):
            raise ValueError(f'unsafe path: {name!r}')
    if 'res' in name.lower().split('/') and not name.startswith('client/android/app/src/main/res/'):
        raise ValueError(f'unsafe runtime path: {name!r}')
    workflow = name.startswith(('.github/workflows/', 'client/.github/workflows/'))
    if not (path.suffix in SOURCE_SUFFIXES or path.name in SOURCE_NAMES or name in SPECIAL_FILES
            or (workflow and path.suffix in {'.yaml', '.yml'})
            or (name.startswith('client/') and name.endswith('.imageset/Contents.json'))
            or (name.startswith('client/') and name.endswith('.appiconset/Contents.json'))):
        raise ValueError(f'unsafe or unreviewed file type: {name!r}')


def sha(data):
    return hashlib.sha256(data).hexdigest()


def git(*args, data=None):
    env = dict(os.environ, GIT_ALLOW_PROTOCOL='', GIT_NO_LAZY_FETCH='1')
    return subprocess.check_output(['git', '--no-replace-objects', *args], input=data, env=env)


def snapshot():
    commit = git('rev-parse', '--verify', 'HEAD^{commit}').decode().strip()
    if git('status', '--porcelain', '--untracked-files=no'):
        raise ValueError('dirty tracked files; review and commit before building')
    entries = []
    tree = git('ls-tree', '-rlz', '--full-tree', commit)
    for record in tree.rstrip(b'\0').split(b'\0'):
        header, path = record.split(b'\t', 1)
        mode, kind, oid, size = header.split()
        if mode not in (b'100644', b'100755') or kind != b'blob':
            raise ValueError(f'not a regular file: {path!r}')
        check_name(path.decode())
        entries.append((path.decode(), int(mode, 8), oid, int(size)))
    if sum(e[3] for e in entries) > MAX_BYTES:
        raise ValueError('source tree exceeds size limit')
    # Request objects in a single process; never open a working-tree payload.
    objects = io.BytesIO(git('cat-file', '--batch', data=b''.join(e[2] + b'\n' for e in entries)))
    files = {}
    for name, mode, oid, size in entries:
        if objects.readline() != oid + b' blob ' + str(size).encode() + b'\n':
            raise ValueError(f'unexpected Git object: {name}')
        files[name] = mode, objects.read(size)
        if objects.read(1) != b'\n':
            raise ValueError(f'incomplete Git object: {name}')
    return commit, files


def versions(files):
    for name in REQUIRED:
        if name not in files or not files[name][1].strip():
            raise ValueError(f'missing or empty release input: {name}')
    version = files[VERSION_FILE][1].decode().removesuffix('\n')
    if len(version) > 64 or not re.fullmatch(rf'{CORE}(?:-(?:alpha|beta|rc)\.{NUMBER})?', version):
        raise ValueError(f'invalid release version in {VERSION_FILE}')
    clients = re.findall(r'^version: *(.*)$', files['client/pubspec.yaml'][1].decode(), re.M)
    if len(clients) != 1 or not re.fullmatch(rf'{CORE}\+{NUMBER}', clients[0]):
        raise ValueError('invalid client/pubspec.yaml version')
    changes = re.split(r'^## ', files['CHANGELOG.md'][1].decode(), maxsplit=2, flags=re.M)
    if (len(changes) < 2 or not changes[1].startswith(f'[{version}]')
            or f'`{clients[0]}`' not in changes[1]):
        raise ValueError('first CHANGELOG.md section must match release and client versions')
    return version, clients[0]


def encode(commit, files):
    if len({n.casefold() for n in files}) != len(files):
        raise ValueError('unsafe case-insensitive file collision')
    for name, (_, data) in files.items():
        check_name(name)
        if CREDENTIAL.search(data):
            raise ValueError(f'possible embedded credential: {name!r}')
        if PRIVATE.search(data) or data.startswith(b'version https://git-lfs.github.com/spec/'):
            raise ValueError(f'possible private key or unresolved LFS pointer: {name!r}')
    version, client = versions(files)
    prefix = f'touchfish-{version}-internal'
    manifest = {'commit': commit, 'version': version, 'client_version': client,
                'internal_only': True, 'files': {n: sha(data) for n, (_, data) in files.items()}}
    metadata = (json.dumps(manifest, sort_keys=True, indent=2) + '\n').encode()
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, 'w', compression=zipfile.ZIP_STORED) as output:
        for name, (mode, data) in sorted({**files, 'MANIFEST.json': (0o100644, metadata)}.items()):
            entry = zipfile.ZipInfo(f'{prefix}/{name}')  # fixed 1980-01-01 timestamp
            entry.create_system = 3
            entry.external_attr = mode << 16
            output.writestr(entry, data)
    if buffer.tell() > MAX_BYTES:
        raise ValueError('bundle exceeds size limit')
    return prefix + '.zip', buffer.getvalue()


def checksum(name, data):
    return f'{sha(data)}  {name}\n'.encode()


def verify(path, expected=None):
    if not path.is_file() or path.stat().st_size > MAX_BYTES:
        raise ValueError('not a regular bundle within the size limit')
    data = path.read_bytes()
    if expected is not None and expected != sha(data):
        raise ValueError('trusted SHA256 mismatch')
    sidecar = path.with_suffix('.zip.sha256')
    if not sidecar.is_file() or sidecar.stat().st_size > 256 or sidecar.read_bytes() != checksum(path.name, data):
        raise ValueError('missing or invalid SHA256 sidecar')
    files = {}
    total = 0
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        for entry in archive.infolist():
            total += entry.file_size
            mode = entry.external_attr >> 16
            if (total > MAX_BYTES or entry.compress_type != zipfile.ZIP_STORED
                    or mode not in (0o100644, 0o100755) or entry.flag_bits & ~0x800):
                raise ValueError('unexpected archive member')
            prefix, name = entry.filename.split('/', 1)
            if prefix != path.stem or name in files:
                raise ValueError('unexpected path or duplicate member')
            files[name] = mode, archive.read(entry)
    commit = json.loads(files.pop('MANIFEST.json')[1])['commit']
    if not re.fullmatch(r'[a-f0-9]{40}(?:[a-f0-9]{24})?', commit):
        raise ValueError('invalid commit identifier')
    # Re-encoding recomputes every member hash and also checks exact coverage,
    # ordering, permissions, ZIP headers and manifest without extracting files.
    if (path.name, data) != encode(commit, files):
        raise ValueError('archive or manifest mismatch')
    print(f'Verified INTERNAL ONLY: {path.name} commit {commit} SHA256 {sha(data)}')


def build(output):
    name, data = encode(*snapshot())
    output.mkdir(mode=0o700, parents=True, exist_ok=True)
    created = []
    try:
        for path, content in ((output / name, data), (output / (name + '.sha256'), checksum(name, data))):
            with path.open('xb') as stream:
                created.append(path)
                os.chmod(path, 0o600)
                stream.write(content)
        verify(output / name, sha(data))
    except BaseException:
        for path in created:
            path.unlink(missing_ok=True)
        raise


def preflight():
    commit, files = snapshot()
    name, _ = encode(commit, files)
    if not any(n in files and files[n][1].strip() for n in ('LICENSE', 'LICENSE.md', 'COPYING')):
        raise ValueError('BLOCKED: missing root server license; internal review only')
    print(f'{name} at {commit}: mechanical checks only; manual rights and release review required')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='action', required=True)
    commands.add_parser('preflight')
    commands.add_parser('build').add_argument('--output', type=Path, default=Path('dist'))
    check = commands.add_parser('verify')
    check.add_argument('archive', type=Path)
    check.add_argument('--sha256', help='independently obtained SHA256 (lowercase)')
    args = parser.parse_args()
    try:
        if args.action == 'build':
            build(args.output)
        elif args.action == 'preflight':
            preflight()
        else:
            verify(args.archive, args.sha256)
    except (OSError, ValueError, KeyError, TypeError, RecursionError, zipfile.BadZipFile,
            NotImplementedError, subprocess.CalledProcessError) as exc:
        sys.exit(f'error: {exc}')


if __name__ == '__main__':
    main()
