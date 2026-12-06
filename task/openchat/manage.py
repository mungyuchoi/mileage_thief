#!/usr/bin/python3
"""Install and run the signed, direct-view KakaoTalk collector in the user's GUI session."""
import argparse
import hashlib
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import time

SRC = Path(__file__).resolve().parent
ROOT = Path.home() / 'Library/Application Support/MileCatchOpenChat'
APP = Path.home() / 'Applications/MileCatch Collector.app'
EXEC = APP / 'Contents/MacOS/MileCatchCollector'
LABEL = 'com.milecatch.openchat.collector'
SCOPE = f'gui/{os.getuid()}'
SERVICE = f'{SCOPE}/{LABEL}'
PERSIST = Path.home() / 'Library/LaunchAgents' / (LABEL + '.plist')
PROBE = ROOT / 'one-shot.plist'
LOG = ROOT / 'collector.log'
HOURS = (9, 15, 21)
SOURCES = ('Collector.swift', 'Photo.swift')


def run(*args, check=True):
    return subprocess.run(list(map(str, args)), check=check, text=True, capture_output=True)


def atomic(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as out:
        out.write(data)
    os.replace(out.name, path)


def loaded(service=SERVICE):
    return run('launchctl', 'print', service, check=False).returncode == 0


def job(path, repeating):
    data = {'Label': LABEL, 'ProgramArguments': [str(EXEC)] + ([] if repeating else ['--request-access']),
            'LimitLoadToSessionType': 'Aqua', 'StandardOutPath': str(LOG),
            'StandardErrorPath': str(LOG), 'ThrottleInterval': 2, 'Umask': 0o077}
    if repeating:
        data['StartCalendarInterval'] = [{'Hour': h, 'Minute': 0} for h in HOURS]
    atomic(path, plistlib.dumps(data))
    run('launchctl', 'bootstrap', SCOPE, path)


def install(signing_identity):
    ROOT.mkdir(mode=0o700, parents=True, exist_ok=True)
    ROOT.chmod(0o700)
    APP.parent.mkdir(parents=True, exist_ok=True)
    info = {'CFBundleIdentifier': LABEL, 'CFBundleExecutable': EXEC.name,
            'CFBundleName': 'MileCatch Collector', 'CFBundleDisplayName': 'MileCatch Collector',
            'CFBundleVersion': '2', 'CFBundleShortVersionString': '2.0',
            'CFBundlePackageType': 'APPL', 'LSUIElement': True,
            'NSAccessibilityUsageDescription': '지정한 마일리지 캐치 방의 말풍선과 사진을 열어 읽습니다.',
            'NSScreenCaptureUsageDescription': '지정한 방에서 연 사진 뷰어의 이미지를 기기에서 글자로 읽습니다.'}
    previous = {}
    if (APP/'Contents/Info.plist').is_file():
        previous = plistlib.loads((APP/'Contents/Info.plist').read_bytes())
    signer = signing_identity or previous.get('MileCatchSigningIdentity')
    if not signer or not re.fullmatch(r'[A-Fa-f0-9]{40}', signer):
        raise RuntimeError('설치 시 마일캐치 개발 인증서의 지문을 --sign-identity로 지정하세요.')
    info['MileCatchSigningIdentity'] = signer
    digest = hashlib.sha256(plistlib.dumps(info))
    for name in SOURCES:
        digest.update((SRC/name).read_bytes())
    version = digest.hexdigest()
    marker = APP/'Contents/Resources/source.sha256'
    if not EXEC.exists() or not marker.exists() or marker.read_text().strip() != version:
        with tempfile.TemporaryDirectory(dir=APP.parent) as tmp:
            bundle = Path(tmp) / APP.name
            contents = bundle / 'Contents'
            program = contents / 'MacOS' / EXEC.name
            program.parent.mkdir(parents=True)
            (contents/'Info.plist').write_bytes(plistlib.dumps(info))
            (contents/'Resources').mkdir()
            (contents/'Resources/source.sha256').write_text(version)
            run('/usr/bin/swiftc', '-O', '-parse-as-library', *(SRC/name for name in SOURCES), '-o', program)
            run('/usr/bin/codesign', '--force', '--timestamp=none', '--sign', signer, bundle)
            run('/usr/bin/codesign', '--verify', '--strict', bundle)
            if APP.exists():
                if not marker.is_file():
                    raise RuntimeError('unexpected application at install location')
                old = Path(tmp)/'old.app'
                APP.rename(old)
                try:
                    bundle.rename(APP)
                except BaseException:
                    old.rename(APP)
                    raise
            else:
                bundle.rename(APP)
    for name in ('review.py', 'direct_review.py', 'review_ui.py', 'publisher.py', 'publish_board.cjs', 'manage.py', '꿀팁 검토.command', '수집 시험 및 예약.command'):
        atomic(ROOT/name, (SRC/name).read_bytes())
        if name.endswith('.command'):
            (ROOT/name).chmod(0o700)


def attempt():
    offset = LOG.stat().st_size if LOG.exists() else 0
    run('launchctl', 'kickstart', SERVICE)
    deadline = time.monotonic() + 240
    while time.monotonic() < deadline:
        time.sleep(.4)
        if not LOG.exists():
            continue
        with LOG.open('rb') as f:
            f.seek(offset)
            lines = f.read().decode(errors='replace').splitlines()
        if 'collection_completed' in lines or any(x.startswith('stopped ') for x in lines):
            print('\n'.join(lines), flush=True)
            return 'collection_completed' in lines
        state = run('launchctl', 'print', SERVICE, check=False)
        if lines and 'state = not running' in state.stdout:
            print('\n'.join(lines), flush=True)
            return False
    print('stopped collector_timeout')
    return False


def verify_enable():
    if PERSIST.exists():
        if loaded():
            print('예약된 수집기로 현재 방을 한 번 읽습니다.', flush=True)
            return 0 if attempt() else 1
        raise RuntimeError('등록 파일이 있으나 작업이 로드되지 않았습니다. status로 확인하세요.')
    if not EXEC.is_file() or not (ROOT/'direct_review.py').is_file():
        raise RuntimeError('직접 읽기 수집기를 먼저 설치하세요.')
    if loaded():
        raise RuntimeError('A verification is already running; check status.')
    job(PROBE, False)
    try:
        if not attempt():
            return 1
        for _ in range(40):
            state = run('launchctl', 'print', SERVICE, check=False)
            if 'state = running' not in state.stdout:
                break
            time.sleep(.15)
        if not attempt():
            return 1
    finally:
        run('launchctl', 'bootout', SERVICE, check=False)
        PROBE.unlink(missing_ok=True)
    for _ in range(40):
        if not loaded():
            break
        time.sleep(.15)
    try:
        job(PERSIST, True)
    except subprocess.CalledProcessError:
        PERSIST.unlink(missing_ok=True)
        raise
    print('enabled daily at 09:00, 15:00, 21:00 Mac local time')
    return 0


def photo_access(request):
    if not EXEC.is_file():
        raise RuntimeError('직접 읽기 수집기를 먼저 설치하세요.')
    label = LABEL + '.photo-permission'
    service = f'{SCOPE}/{label}'
    if loaded(service):
        raise RuntimeError('사진 읽기 권한을 확인하는 중입니다.')
    with tempfile.TemporaryDirectory(dir=ROOT) as folder:
        output = Path(folder)/'result'
        plist = Path(folder)/'probe.plist'
        flag = '--request-photo-access' if request else '--check-photo-access'
        atomic(plist, plistlib.dumps({'Label': label, 'ProgramArguments': [str(EXEC), flag],
               'RunAtLoad': True, 'LimitLoadToSessionType': 'Aqua', 'StandardOutPath': str(output),
               'StandardErrorPath': str(output), 'Umask': 0o077}))
        run('launchctl', 'bootstrap', SCOPE, plist)
        try:
            deadline = time.monotonic() + (90 if request else 10)
            while time.monotonic() < deadline:
                lines = output.read_text().splitlines() if output.exists() else []
                if 'photo_access_granted' in lines:
                    print('photo_access_granted'); return 0
                if 'photo_access_required' in lines or any(x.startswith('stopped ') for x in lines):
                    print('photo_access_required'); return 1
                time.sleep(.3)
            print('photo_permission_request_pending' if request else 'photo_permission_check_timeout')
            return 1
        finally:
            run('launchctl', 'bootout', service, check=False)


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    subs = parser.add_subparsers(dest='mode', required=True)
    setup = subs.add_parser('install')
    setup.add_argument('--sign-identity')
    permissions = subs.add_parser('photo-access')
    permissions.add_argument('--request', action='store_true')
    for mode in ('verify-enable', 'status', 'disable', 'publisher-setup'):
        subs.add_parser(mode)
    args = parser.parse_args()
    if args.mode == 'install':
        install(args.sign_identity)
    elif args.mode == 'publisher-setup':
        subprocess.run(['/usr/bin/python3', str(ROOT/'publisher.py'), 'configure'], check=True)
    elif args.mode == 'verify-enable':
        return verify_enable()
    elif args.mode == 'photo-access':
        return photo_access(args.request)
    elif args.mode == 'status':
        print('calendar:', PERSIST.exists(), 'loaded:', loaded())
        print('\n'.join(LOG.read_text().splitlines()[-12:]) if LOG.exists() else 'no runs')
    elif args.mode == 'disable':
        if loaded():
            run('launchctl', 'bootout', SERVICE)
        PERSIST.unlink(missing_ok=True)
        PROBE.unlink(missing_ok=True)
    return 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (OSError, RuntimeError, subprocess.CalledProcessError) as err:
        print(getattr(err, 'stderr', '') or str(err), file=sys.stderr)
        sys.exit(1)
