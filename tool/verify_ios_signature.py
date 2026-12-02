"""Verify an exported App Store IPA on macOS before publishing it as an artifact."""
import hashlib
import json
import plistlib
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

ipa = Path(sys.argv[1]).resolve()
expected_build = sys.argv[2] if len(sys.argv) > 2 else '16'
expected_sdk = sys.argv[3] if len(sys.argv) > 3 else None
with tempfile.TemporaryDirectory(prefix='lombard-ipa-verify-') as directory:
    root = Path(directory).resolve()
    with zipfile.ZipFile(ipa) as archive:
        assert archive.testzip() is None, 'Invalid IPA archive'
        for entry in archive.namelist():
            assert (root/entry).resolve().is_relative_to(root), 'Unsafe IPA path'
    # ditto preserves executable permissions and framework symlinks on macOS.
    subprocess.run(['ditto', '-x', '-k', str(ipa), str(root)], check=True)
    app, = (root/'Payload').glob('*.app')
    subprocess.run(['codesign', '--verify', '--deep', '--strict', '--verbose=2', str(app)], check=True)
    signed = subprocess.run(['codesign', '-d', '--entitlements', ':-', str(app)], capture_output=True, check=True)
    entitlements = plistlib.loads(signed.stdout)
    profile = plistlib.loads(subprocess.check_output(['security', 'cms', '-D', '-i', str(app/'embedded.mobileprovision')]))
    info = plistlib.loads((app/'Info.plist').read_bytes())
    assert info['CFBundleIdentifier'] == 'best.app.lombardspb'
    assert info['CFBundleShortVersionString'] == '2.1.0'
    assert str(info['CFBundleVersion']) == expected_build
    if expected_sdk:
        assert info.get('DTSDKName') == 'iphoneos' + expected_sdk, 'Unexpected iOS SDK'
        assert str(info.get('DTXcode', '')).startswith('27'), 'Expected Xcode 27'
    assert entitlements['application-identifier'] == '6HX923ZVDW.best.app.lombardspb'
    assert entitlements['com.apple.developer.team-identifier'] == '6HX923ZVDW'
    assert entitlements.get('aps-environment') == 'production', 'Production APNs entitlement missing'
    assert entitlements.get('get-task-allow') is False, 'Debug signing is not allowed'
    assert not profile.get('ProvisionedDevices') and not profile.get('ProvisionsAllDevices'), 'Expected App Store profile'
    assert profile['TeamIdentifier'] == ['6HX923ZVDW']
    report = {
        'file': ipa.name,
        'signed': True,
        'signature_verified_on_macos': True,
        'distribution': 'app-store',
        'bundle_id': info['CFBundleIdentifier'],
        'version': info['CFBundleShortVersionString']+'+'+str(info['CFBundleVersion']),
        'sdk': info.get('DTSDKName'),
        'xcode': info.get('DTXcode'),
        'xcode_build': info.get('DTXcodeBuild'),
        'minimum_ios': info.get('MinimumOSVersion'),
        'team_id': '6HX923ZVDW',
        'aps_environment': entitlements['aps-environment'],
        'profile': profile['Name'],
        'profile_expires': profile['ExpirationDate'].isoformat(),
        'sha256': hashlib.sha256(ipa.read_bytes()).hexdigest(),
    }
    (ipa.parent/'SIGNATURE-REPORT.json').write_text(json.dumps(report, indent=2), encoding='utf-8')
    print(json.dumps(report, indent=2))
