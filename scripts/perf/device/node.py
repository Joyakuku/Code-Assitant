"""Measure cold tsnet stages in a disposable, unsigned Harmony project only."""
from pathlib import Path
import sys

here = Path(__file__).resolve().parent
root = Path(sys.argv[1]).resolve()
main = root / 'entry/src/main'
go = root / 'tsnet/main.go'
profile = root / 'build-profile.json5'
if (root == (here.parents[2] / 'mobile/harmony').resolve() or not go.is_file()
        or (profile.exists() and 'storePassword' in profile.read_text())):
    raise ValueError('expected disposable unsigned project')


def patch(path, before, after):
    source = path.read_text()
    if path.resolve() != path or source.count(before) != 1:
        raise ValueError('unexpected file layout ' + path.name)
    path.write_text(source.replace(before, after))


patch(go, '"errors"', '"errors"\n\t"fmt"')
patch(go, 'var state struct {', '''var timing struct {
    start time.Time
    vault, started, running, dialed, ready, observed int64
    attempts, polls int
}
var state struct {''')
patch(go, 'state.phase = "starting"', '''state.phase = "starting"
    timing.start = time.Now()
    timing.attempts, timing.polls = 0, 0
    timing.vault, timing.started, timing.running, timing.dialed, timing.ready, timing.observed = -1,-1,-1,-1,-1,-1''')
patch(go, 'name := "harmony-bridge"', '''state.Lock()
    timing.vault = time.Since(timing.start).Milliseconds()
    state.Unlock()
    name := "harmony-bridge"''')
patch(go, 'defer s.Close()', '''defer s.Close()
    state.Lock()
    timing.started = time.Since(timing.start).Milliseconds()
    state.Unlock()''')
patch(go, 'report("dialing", "")', '''state.Lock()
    timing.running = time.Since(timing.start).Milliseconds()
    state.Unlock()
    report("dialing", "")''')
patch(go, 'host, lc.Status, s.Dial)', '''host, lc.Status, func(c context.Context, network, addr string) (net.Conn, error) {
        state.Lock()
        timing.attempts++
        state.Unlock()
        conn, err := s.Dial(c, network, addr)
        if err == nil {
            state.Lock()
            timing.dialed = time.Since(timing.start).Milliseconds()
            state.Unlock()
        }
        return conn, err
    })''')
patch(go, 'state.listener = listener', '''timing.ready = time.Since(timing.start).Milliseconds()
    state.listener = listener''')
patch(go, 'if login != 0 {', '''if login == 2 {
        return C.CString(fmt.Sprintf("%d,%d,%d,%d,%d,%d,%d,%d",timing.vault,timing.started,
            timing.running,timing.dialed,timing.ready,timing.observed,timing.attempts,timing.polls))
    }
    if login == 0 && state.cancel != nil {
        timing.polls++
        if strings.HasPrefix(state.phase, "ready:") && timing.observed < 0 {
            timing.observed = time.Since(timing.start).Milliseconds()
        }
    }
    if login != 0 {''')
patch(main / 'cpp/private_net.h', 'if (command == "stop") {', '''if (command == "node-times") {
                char *value = status(2);
                if (value) { reply = value; free(value); }
            } else if (command == "stop") {''')
network = main / 'ets/services/PrivateNetwork.ets'
patch(network, '  private prefs?:', '  labDelay: number = 350;\n  private prefs?:')
if "reuse || status === 'dialing' ? 50 : 350" in network.read_text():
    patch(network, "reuse || status === 'dialing' ? 50 : 350",
          "reuse ? 50 : status === 'dialing' ? this.labDelay : 350")
else:
    patch(network, 'reuse ? 50 : 350', 'reuse ? 50 : this.labDelay')
page = main / 'ets/pages/Index.ets'
source = (here / 'NodePage.ets.in').read_text()
patch(page, page.read_text(), source)
routes = main / 'resources/base/profile/main_pages.json'
patch(routes, routes.read_text(), '{"src":["pages/Index"]}\n')
