"""Build only in the provided intermediate directory. Never edit GOROOT."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

source = Path(__file__).resolve().parent
sdk, output = map(lambda s: Path(s).resolve(), sys.argv[1:])
env = dict(os.environ, GOOS='linux', GOARCH='arm64', CGO_ENABLED='1',
           GOWORK='off', GOTOOLCHAIN='local', OHOS_NATIVE=str(sdk))
if subprocess.check_output(['go', 'env', 'GOVERSION'], env=env, text=True).strip().split('-')[0] != 'go1.27.5':
    raise SystemExit('Harmony tsnet requires Go 1.27.5 for the ARM64 runtime overlay')
output.parent.mkdir(parents=True, exist_ok=True)
with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
    work = Path(tmp)
    cc = work / 'clang.sh'
    cc.write_text('#!/bin/sh\nexec "$OHOS_NATIVE/llvm/bin/clang" --target=aarch64-linux-ohos '
                  '--sysroot="$OHOS_NATIVE/sysroot" "$@"\n')
    cc.chmod(0o700)
    env['CC'] = '"' + str(cc) + '"'
    subprocess.run([sys.executable, source / 'overlay.py'], env=env, cwd=work, check=True)
    subprocess.run(['go', 'build', '-mod=readonly', '-buildvcs=false', '-tags=ts_omit_logtail,netcgo',
                    '-overlay', work / 'overlay.json', '-trimpath', '-buildmode=c-shared',
                    '-ldflags=-s -w -extldflags=-Wl,-soname,libbridge_tsnet.so',
                    '-o', work / output.name, '.'], env=env, cwd=source, check=True)
    (work / output.name).replace(output)
