"""Fail a build if any unintended data file ended up in the app bundle."""
import plistlib
import sys
from pathlib import Path

root = Path(sys.argv[1])
info = plistlib.loads((root / 'Info.plist').read_bytes())
required = {'Info.plist', info['CFBundleExecutable'], 'Preview.ttf', 'Digits.ttf', 'Preview-OFL.txt', 'Licenses.txt'}
allowed = required | {'Assets.car', 'PkgInfo', '_CodeSignature/CodeResources'}
found = set()
for f in root.rglob('*'):
    if not f.is_file():
        continue
    name = f.relative_to(root).as_posix()
    if f.is_symlink() or not (name in allowed or (name.startswith('AppIcon') and name.endswith('.png'))):
        sys.exit('Unexpected file in application bundle: ' + name)
    found.add(name)
if required - found:
    sys.exit(f'Missing resources: {required-found}')
print('Application resources checked. No firmware or flash image.')
