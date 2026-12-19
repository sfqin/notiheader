#!/usr/bin/env python3
"""Check the unpacked app, including native code nested inside frameworks and XPCs."""
import argparse
import plistlib
import subprocess
import sys
from pathlib import Path


def run(*args):
    return subprocess.check_output(args, text=True).strip()


def require(ok, message):
    if not ok:
        raise ValueError(message)


def check(bundle, public=False):
    plist = plistlib.loads((bundle / 'Contents/Info.plist').read_bytes())
    require(plist.get('CFBundleIdentifier') == 'io.notiheader.app', 'unexpected bundle identifier')
    require(plist.get('LSMinimumSystemVersion') == '14.0', 'unexpected minimum macOS')
    if public:
        require(not any(k.startswith(('SU', 'NotiHeaderLocalUpdate')) for k in plist),
                'public download must not configure a private or unverified update feed')
        require(not (bundle / 'Contents/Frameworks').exists(), 'unexpected private or unverified updater')
    required = {'Contents/MacOS/NotiHeader', 'Contents/MacOS/nh'}
    # Default public builds have no embedded plugins, diagnostic files, private feed,
    # profiles or framework. Add new public resources deliberately.
    public_files = required | {'Contents/Info.plist', 'Contents/_CodeSignature/CodeResources',
                               'Contents/Resources/AppIcon.icns'}
    public_files.update('Contents/Resources/AgentIcons/' + icon + '.png' for icon in (
        'antigravity', 'claude-code', 'codebuddy', 'codex', 'doubao', 'gemini', 'muse', 'opencode',
        'qwen', 'workbuddy'))
    found = set()
    for p in sorted(bundle.rglob('*')):
        if p.is_symlink():
            require(not public, 'unexpected public package symlink')
            dest = p.resolve(strict=True)
            require(bundle in dest.parents, 'bundle symlink escapes the package: ' + str(p))
            continue
        if not p.is_file():
            continue
        rel = p.relative_to(bundle).as_posix()
        if public:
            require(rel in public_files, 'unexpected file in public package: ' + rel)
        desc = run('/usr/bin/file', '-b', str(p))
        if not desc.startswith('Mach-O'):
            continue
        found.add(rel)
        require(sorted(run('/usr/bin/lipo', '-archs', str(p)).split()) == ['arm64', 'x86_64'],
                'expected both native slices: ' + rel)
        for arch in ('arm64', 'x86_64'):
            metadata = run('/usr/bin/xcrun', 'vtool', '-arch', arch, '-show-build', str(p))
            fields = [line.split() for line in metadata.splitlines()]
            def values(key):
                return [f[1] for f in fields if len(f) == 2 and f[0] == key]
            require(values('platform') == ['MACOS'], 'unexpected Mach-O platform: ' + rel)
            minimum = values('minos')
            require(len(minimum) == 1, 'missing deployment version: ' + rel)
            parts = [int(s) for s in minimum[0].split('.')]
            version = tuple((parts + [0, 0])[:3])
            require(version <= (14, 0, 0), 'slice requires newer than macOS 14.0: ' + rel)
            if rel in required:
                require(version == (14, 0, 0), 'unexpected product deployment target: ' + rel)
            print(f'{rel}\t{arch}\tmacOS {minimum[0]}')
        subprocess.run(['/usr/bin/codesign', '--verify', '--all-architectures', '--strict', str(p)], check=True)
    require(required <= found, 'missing native main executable or bundled command')
    subprocess.run(['/usr/bin/codesign', '--verify', '--all-architectures', '--deep', '--strict', str(bundle)], check=True)
    print('Verified', len(found), 'Mach-O files,', 2 * len(found), 'slices and strict signatures.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--public', action='store_true', help='verify the default GitHub download (without Sparkle)')
    args = parser.parse_args()
    try:
        check(args.app.resolve(strict=True), args.public)
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
