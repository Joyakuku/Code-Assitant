"""Isolated host stack and measurement-only Harmony overlay."""
from pathlib import Path
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def patch(path, old, new):
    source = path.read_text()
    if source.count(old) != 1:
        raise RuntimeError(f'layout mismatch in {path.name}')
    path.write_text(source.replace(old, new))


def stack(work):
    folder = work / 'stack'
    folder.mkdir()
    origin = ROOT / 'mobile/harmony/tsnet'
    for name in ('go.mod', 'go.sum'):
        shutil.copyfile(origin / name, folder / name)
    with (folder / 'go.mod').open('a') as out:
        out.write('\nrequire github.com/quic-go/quic-go v0.57.1\n')
    with (folder / 'go.sum').open('a') as out:
        out.write((HERE / 'quic.sum').read_text())
    probe = folder / 'internal/probe'
    probe.mkdir(parents=True)
    link = probe / 'link.go'
    shutil.copyfile(origin / 'internal/probe/link.go', link)
    patch(link, '"gvisor.dev/gvisor/pkg/tcpip/transport/tcp"',
          '"gvisor.dev/gvisor/pkg/tcpip/transport/tcp"\n "gvisor.dev/gvisor/pkg/tcpip/transport/udp"')
    patch(link, '{tcp.NewProtocol}', '{tcp.NewProtocol,udp.NewProtocol}')
    patch(link, 'channel.New(2048, 1500,', 'channel.New(2048, 1280,')
    shutil.copyfile(HERE / 'datagram.go.in', probe / 'datagram.go')
    shutil.copyfile(HERE / 'transport.go.in', folder / 'main.go')
    shutil.copyfile(HERE / 'transport_test.go.in', folder / 'main_test.go')
    subprocess.run(['go', 'test', '-mod=readonly', '-count=1', '.'], cwd=folder, check=True,
                   stdout=subprocess.PIPE, timeout=240)
    subprocess.run(['go', 'build', '-mod=readonly', '-buildvcs=false', '-o', work / 'bench', '.'],
                   cwd=folder, check=True, timeout=240)
    return work / 'bench'


def overlay(project):
    """Only patch the disposable copy from the laboratory's own build directory."""
    parent = (ROOT/'.local/harmony-perf-lab').resolve()
    if not project.resolve().is_relative_to(parent) or project.is_symlink():
        raise ValueError('disposable stage required')
    entry = project/'entry/src/main'
    cpp = entry/'cpp'
    pages = entry/'ets/pages'
    for folder in (cpp, pages, project/'tsnet'):
        if not folder.resolve().is_relative_to(project.resolve()):
            raise ValueError('invalid stage')
    for name in ('route', 'route_test'):
        shutil.copyfile(HERE/(name+'.go.in'), project/'tsnet'/('media_'+name+'.go'))
    shutil.copyfile(HERE/'MediaLab.ets.in',pages/'MediaLab.ets')
    shutil.copyfile(HERE/'caps.h.in',cpp/'media_caps.h')
    patch(cpp/'bridge_cloud.cpp','#include "private_net.h"',
          '#include "private_net.h"\n#include "media_caps.h"')
    patch(cpp/'bridge_cloud.cpp','{"privateNet",',
          '{"mediaCaps", nullptr, MediaCaps, nullptr, nullptr, nullptr, napi_default, nullptr},\n        {"privateNet",')
    with (cpp/'types/libbridge_cloud/index.d.ts').open('a') as f:
        f.write('\nexport const mediaCaps: () => string;\n')
    with (cpp/'CMakeLists.txt').open('a') as f:
        f.write('\ntarget_link_libraries(bridge_cloud PUBLIC libnative_media_codecbase.so libnative_media_core.so)\n')
    page=pages/'WorkspacePage.ets'
    patch(page,'import { GatewayHttp }',"import { MediaLab } from './MediaLab';\nimport { GatewayHttp }")
    patch(page,"          Text('本次保留最近", "          MediaLab()\n          Text('本次保留最近")


def measurement(work, folder, build, check_only, trial=None):
    import hashlib
    project, generated, meta, source = build.stage(work, False)
    overlay(project)
    # Validate the signed probe's page and ability hooks on a disposable
    # project before a device slot can be consumed. No clips or device I/O.
    if check_only and trial is None:
        signed_overlay(project, generated, [], '0' * 24, 5)
    sources = signed_overlay(project, generated, *trial) if trial else {}
    meta_result = dict(source=source, version=meta['versionName'],stage=build.tree(project))
    if trial:
        meta_result["clips"] = sources
    build.run('media-route', ['go','test','-count=1','-mod=readonly','-run','^TestMediaIsolation$','.'],
              cwd=project/'tsnet')
    if check_only:
        return meta_result
    sdk, profile, reference, _, _ = build.configure(work)
    build.signing(profile,project)
    build.run('ohpm',['ohpm','install'],project)
    native = project/'entry/libs/arm64-v8a/libbridge_tsnet.so'
    build.run('tsnet',[*build.PYTHON,project/'tsnet/build.py',sdk/'native',native],project)
    build.run('hvigor',['hvigorw','--mode','module','-p','module=entry@default','-p','product=default',
                        '-p','buildMode=debug','assembleHap','--no-daemon'],project)
    hap = project/'entry/build/default/outputs/default/entry-default-signed.hap'
    build.check_package(sdk,hap,reference,work,meta,generated,False,media=True)
    shutil.copyfile(hap,folder/'measurement-only.hap')
    meta_result['sha256']=hashlib.sha256(hap.read_bytes()).hexdigest()
    return meta_result


def signed_overlay(project, generated, jobs, token, seconds):
    import json
    from media import fixture
    entry=project/'entry/src/main'
    cpp=entry/'cpp'
    pages=entry/'ets/pages'
    for src,dst in [('codec.cpp','codec.cpp'),('media_napi.h.in','media_napi.h')]:
        shutil.copyfile(HERE/src,cpp/dst)
    patch(cpp/'bridge_cloud.cpp','#include "media_caps.h"','#include "media_caps.h"\n#include "media_napi.h"')
    patch(cpp/'bridge_cloud.cpp','{"mediaCaps",','''{"mediaTable", nullptr, MediaTable, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"mediaDecode", nullptr, MediaDecode, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"mediaReset", nullptr, MediaReset, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"mediaDrain", nullptr, MediaDrain, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"mediaStop", nullptr, MediaStop, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"mediaCaps",''')
    with (cpp/'types/libbridge_cloud/index.d.ts').open('a') as f:
        f.write("""export const mediaTable: () => string;
export const mediaReset: (end: string) => string;
export const mediaDrain: () => string;
export const mediaStop: () => string;
export const mediaDecode: (clip: ArrayBuffer, codec: number, size: number, fps: number, seconds: number, surface: string) => string;
""")
    with (cpp/'CMakeLists.txt').open('a') as f:
        f.write('\ntarget_link_libraries(bridge_cloud PUBLIC libnative_media_vdec.so libnative_window.so)\n')
    page=(HERE/'MediaProbe.ets.in').read_text().replace('__TOKEN__',token).replace('__JOBS__',json.dumps(jobs))
    (pages/'MediaProbe.ets').write_text(page.replace('__SECONDS__',str(seconds)))
    patch(entry/'resources/base/profile/main_pages.json','"pages/Index"','"pages/Index", "pages/MediaProbe"')
    patch(pages/'WorkspacePage.ets', "          MediaLab()", """          ActionButton({ label: '串流与草图实验', secondary: true, action: () => {
            this.getUIContext().getRouter().pushUrl({ url: 'pages/MediaProbe' }).catch(() => {});
          } })""")
    ability=entry/'ets/entryability/EntryAbility.ets'
    patch(ability,'  onCreate(want:', '  private probe: boolean = false;\n  onCreate(want:')
    patch(ability,'webview.WebviewController.initializeWebEngine();',f"""this.probe = want.parameters?.['mediaTrial'] === '{token}';
    if (this.probe) {{ AppStorage.setOrCreate<string>('mediaEnd', String(want.parameters?.['mediaEnd'] ?? '')); }}
    webview.WebviewController.initializeWebEngine();""")
    # Keep both the ability's owner and the shared stage assignment intact.
    patch(ability,"    windowStage.loadContent('pages/Index',","""    if (this.probe) {
      AppStorage.setOrCreate<boolean>('mediaAuto', true);
      windowStage.loadContent('pages/MediaProbe');
      return;
    }
    windowStage.loadContent('pages/Index',""")
    sources={}
    for level,codec,*_ in jobs:
        name=f'clip{level}{codec}.bin'
        if name not in sources:
            sources[name],clip=fixture(level,('h264','hevc')[codec])
            (generated/name).write_bytes(clip)
    return sources
