#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# Authentic fixture generation copied from scripts/appstore/package-tests.sh.
# No dummy resources and no removal of canonical test resources.
if [ ! -f "$ROOT/tests/fixtures/generic-injection25/GenericLaunch25Fixture.ipa" ] || [ ! -f "$ROOT/tests/fixtures/exact-hooks25/ExactLaunch25Fixture.ipa" ]; then
  if xcrun --sdk iphoneos clang --version >/dev/null 2>&1; then
    cd "$ROOT"
    mkdir -p build/GenericLaunch/Payload/GenericLaunch25.app
    xcrun --sdk iphoneos clang -target arm64-apple-ios18.0 -fobjc-arc tests/fixtures/generic-injection25/LaunchHost.m -framework UIKit -framework Foundation -Wl,-headerpad,4096 -o build/GenericLaunch/Payload/GenericLaunch25.app/GenericLaunch25
    python3 - <<'PY'
import pathlib,plistlib
app=pathlib.Path('build/GenericLaunch/Payload/GenericLaunch25.app')
(app/'Info.plist').write_bytes(plistlib.dumps(dict(CFBundleIdentifier='com.mirsa.ci.genericlaunch25',CFBundleExecutable='GenericLaunch25',CFBundlePackageType='APPL',CFBundleVersion='1',CFBundleShortVersionString='1.0')))
PY
    codesign --force --sign - build/GenericLaunch/Payload/GenericLaunch25.app
    (cd build/GenericLaunch && zip -q -r ../../tests/fixtures/generic-injection25/GenericLaunch25Fixture.ipa Payload)
    mkdir -p build/ExactLaunch/Payload/ExactLaunch25.app
    xcrun --sdk iphoneos clang -target arm64-apple-ios18.0 -fobjc-arc tests/fixtures/exact-hooks25/ExactLaunch25.m -framework UIKit -framework Foundation -Wl,-headerpad,4096 -o build/ExactLaunch/Payload/ExactLaunch25.app/ExactLaunch25
    python3 - <<'PY25'
import pathlib,plistlib,hashlib
for name,digest in [('Alaa','04afc06b8a95d5ef1761bfa221bd1386f8762452970226d3c1ff64a4642d6565'),('MirsaHookTest','58e1161b49abb5ff332d6d9a368ab2d04c83a67d904b4cd5e92360b807b88997')]:
    assert hashlib.sha256(pathlib.Path('tests/fixtures/exact-hooks25/'+name+'.dylib').read_bytes()).hexdigest()==digest
app=pathlib.Path('build/ExactLaunch/Payload/ExactLaunch25.app')
info=dict(CFBundleIdentifier='com.mirsa.ci.exactlaunch25',CFBundleExecutable='ExactLaunch25',CFBundlePackageType='APPL',CFBundleVersion='1',CFBundleShortVersionString='1.0',CFBundleSupportedPlatforms=['iPhoneOS'],LSRequiresIPhoneOS=True,UILaunchScreen={},UIApplicationSceneManifest={'UIApplicationSupportsMultipleScenes':False,'UISceneConfigurations':{'UIWindowSceneSessionRoleApplication':[{'UISceneConfigurationName':'Exact25','UISceneDelegateClassName':'ExactScene25'}]}})
(app/'Info.plist').write_bytes(plistlib.dumps(info))
PY25
    codesign --force --sign - build/ExactLaunch/Payload/ExactLaunch25.app
    (cd build/ExactLaunch && zip -q -r ../../tests/fixtures/exact-hooks25/ExactLaunch25Fixture.ipa Payload)
  else
    echo "iOS SDK required to generate authentic launch fixtures." >&2
    exit 1
  fi
fi
