"""Run against the Git index. Intentional source-only repository."""
from pathlib import PurePosixPath
import subprocess
import sys

def git(*args):
    return subprocess.check_output(['git', *args])

bad = []
for raw in git('ls-files', '--cached', '-z').split(b'\0'):
    if not raw:
        continue
    path = PurePosixPath(raw.decode())
    data = git('show', ':' + str(path))
    if (path.suffix.lower() not in {'.swift','.h','.inc','.m','.c','.py','.md','.sh',
                                     '.yml','.txt','.sha256','.ini'} and
            str(path) not in {'.gitignore','LICENSE'}):
        bad.append(path)
    if b'\0' in data or len(data) > 512*1024:
        bad.append(path)
    try:
        data.decode('utf-8')
    except UnicodeDecodeError:
        bad.append(path)
if bad:
    sys.exit('Review unexpected files: ' + ', '.join(map(str, bad)))
print('Source index contains only text files.')
