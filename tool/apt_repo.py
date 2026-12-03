#!/usr/bin/env python3
"""Builds the signed apt repository for the launcher's userland.

Usage: apt_repo.py OUT_DIR DEB_DIR [DEB_DIR ...]
Needs GNUPGHOME pointing at the signing key (kept outside this repo, see
~/.config/terminal-launcher/apt-gnupg). Layout matches Termux:
  OUT/pool/main/<deb>
  OUT/dists/stable/main/binary-aarch64/Packages(.gz)
  OUT/dists/stable/{Release,InRelease,Release.gpg}
"""
import gzip
import hashlib
import io
import os
import re
import shutil
import subprocess
import sys
import tarfile
import time

ARCHES = ('aarch64', 'all')


def control_of(deb):
    names = subprocess.run(['ar', 't', deb], capture_output=True, text=True, check=True).stdout.split()
    member = next(n for n in names if n.startswith('control.tar'))
    data = subprocess.run(['ar', 'p', deb, member], capture_output=True, check=True).stdout
    with tarfile.open(fileobj=io.BytesIO(data)) as t:
        m = next(x for x in t.getmembers() if x.name.lstrip('./') == 'control')
        return t.extractfile(m).read().decode().strip()


def digests(path):
    h = {k: hashlib.new(k) for k in ('md5', 'sha1', 'sha256')}
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            for x in h.values():
                x.update(chunk)
    return {k: v.hexdigest() for k, v in h.items()}


def main():
    out, sources = sys.argv[1], sys.argv[2:]
    assert os.environ.get('GNUPGHOME'), 'set GNUPGHOME to the signing key folder'
    pool = os.path.join(out, 'pool', 'main')
    binary = os.path.join(out, 'dists', 'stable', 'main', 'binary-aarch64')
    os.makedirs(pool, exist_ok=True)
    os.makedirs(binary, exist_ok=True)

    newest = {}
    for src in sources:
        for name in os.listdir(src):
            m = re.match(r'^([^_]+)_([^_]+)_([^_]+)\.deb$', name)
            if not m or m.group(3) not in ARCHES or m.group(1).endswith('-static'):
                continue
            # One version per package: the newest file wins.
            path = os.path.join(src, name)
            if m.group(1) not in newest or os.path.getmtime(path) > os.path.getmtime(newest[m.group(1)]):
                newest[m.group(1)] = path

    stanzas = []
    for pkg in sorted(newest):
        path = newest[pkg]
        name = os.path.basename(path)
        dest = os.path.join(pool, name)
        if not os.path.exists(dest) or os.path.getsize(dest) != os.path.getsize(path):
            shutil.copy(path, dest)
        d = digests(dest)
        stanzas.append('\n'.join([
            control_of(dest),
            f'Filename: pool/main/{name}',
            f'Size: {os.path.getsize(dest)}',
            f'MD5sum: {d["md5"]}',
            f'SHA1: {d["sha1"]}',
            f'SHA256: {d["sha256"]}',
        ]))
    packages = ('\n\n'.join(stanzas) + '\n').encode()
    with open(os.path.join(binary, 'Packages'), 'wb') as f:
        f.write(packages)
    with gzip.GzipFile(os.path.join(binary, 'Packages.gz'), 'wb', mtime=0) as f:
        f.write(packages)

    dist = os.path.join(out, 'dists', 'stable')
    files = ['main/binary-aarch64/Packages', 'main/binary-aarch64/Packages.gz']
    lines = [
        'Origin: Terminal Launcher',
        'Label: Terminal Launcher',
        'Suite: stable',
        'Codename: stable',
        'Architectures: aarch64 all',
        'Components: main',
        'Date: ' + time.strftime('%a, %d %b %Y %H:%M:%S UTC', time.gmtime()),
    ]
    for field, key in (('MD5Sum', 'md5'), ('SHA1', 'sha1'), ('SHA256', 'sha256')):
        lines.append(field + ':')
        for rel in files:
            p = os.path.join(dist, rel)
            lines.append(f' {digests(p)[key]} {os.path.getsize(p)} {rel}')
    release = os.path.join(dist, 'Release')
    with open(release, 'w') as f:
        f.write('\n'.join(lines) + '\n')
    for args, target in ((['--clearsign'], 'InRelease'), (['--detach-sign', '--armor'], 'Release.gpg')):
        path = os.path.join(dist, target)
        if os.path.exists(path):
            os.remove(path)
        subprocess.run(['gpg', '--batch', '--yes', *args, '-o', path, release], check=True)
    print(f'{len(stanzas)} packages -> {out}')


if __name__ == '__main__':
    main()
