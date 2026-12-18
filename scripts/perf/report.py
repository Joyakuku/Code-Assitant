"""Build an offline report from allowlisted numeric fields, never from raw HTTP logs."""
import argparse
from collections import Counter
from hashlib import sha256
from html import escape
import json
import math
from pathlib import Path
import re
from statistics import median

if __package__:
    from .trace import attribute_windows
else:
    from trace import attribute_windows


def rows(name):
    path = root / (name + '.jsonl')
    if not path.exists():
        return []
    return [json.loads(line) for line in path.read_text().splitlines() if line]


def fmt(n):
    return (f'{n:.5f}' if 0 < abs(n) < 1 else f'{n:,.2f}') if isinstance(n, float) else f'{n:,}' if type(n) is int else str(n)


def pct(a, p=.95):
    return sorted(a)[math.ceil(len(a)*p)-1] if len(a) >= 20 else '—'


def table(labels, data, css=''):
    head = ''.join('<th>'+escape(x)+'</th>' for x in labels.split('|'))
    body = ''.join('<tr>'+''.join('<td>'+escape(fmt(x))+'</td>' for x in row)+'</tr>' for row in data)
    return f'<div class="scroll"><table class="{css}"><thead><tr>{head}</tr></thead><tbody>{body}</tbody></table></div>'


def section(title, body):
    return '<section><h2>'+escape(title)+'</h2>'+body+'</section>'


def block(title, body):
    return '<details><summary>'+escape(title)+'</summary>'+body+'</details>'


def numeric(values):
    return [v for v in values if type(v) in (int, float) and math.isfinite(v)]


def header(run):
    return """<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
<title>私网工作台 · 性能证据</title><style>
*{box-sizing:border-box}body{margin:0;color:#122d36;background:#f1f5f3;font:16px/1.7 system-ui,sans-serif}
main,header>div{max-width:1140px;margin:auto;padding:24px}header{background:#123941;color:#f4fffb;padding:24px 0}
header span{letter-spacing:2px;color:#86dccc;font-size:13px}h1{font-size:clamp(26px,4vw,44px);line-height:1.25;margin:16px 0}
h2{font-size:22px;line-height:1.35;margin:0 0 16px}h3{font-size:16px;margin:18px 0 6px}
section,.card{background:white;border:1px solid #dce5df;border-radius:16px;padding:24px;margin-bottom:18px;min-width:0}
.grid{display:grid;gap:16px;grid-template-columns:repeat(3,1fr)}.card b{display:block;font-size:28px;color:#086c61}
p{margin:10px 0;color:#445e65}header p{color:#d2ebe4}.alert{padding:13px 16px;background:#fff2db;color:#794400;border-radius:9px}
.scroll{max-width:100%;overflow:auto}table{border-collapse:collapse;width:100%;text-align:left;font-size:14px;font-variant-numeric:tabular-nums}
th,td{padding:10px 12px;vertical-align:top;border-bottom:1px solid #e5ecea;min-width:90px}th{background:#eef6f3;color:#316258;font-weight:600}
td:first-child{font-weight:600}tr:hover{background:#f5faf9}summary{cursor:pointer;font-weight:600;padding:14px 0;color:#12615b}
select,input{padding:9px;border-radius:8px;border:1px solid #b6cdc7;margin:4px;font:inherit;max-width:100%;background:white;color:#163d44}
code{overflow-wrap:anywhere}small{color:#506c73}details+details{border-top:1px solid #e5ecea}
.bar{height:10px;background:#e1edea;border-radius:8px;overflow:hidden}.bar i{display:block;height:100%;background:#148573}
.track{display:grid;grid-template-columns:110px minmax(100px,1fr) 100px;gap:12px;align-items:center;font:13px/2 monospace}
#flow{max-height:370px;overflow:auto;margin-top:14px}a{color:#006c62}nav a{margin-right:20px;font-weight:600}
@media(max-width:700px){.grid{grid-template-columns:1fr;gap:0}section,.card{padding:15px}main,header>div{padding:12px}table{min-width:680px}.track{grid-template-columns:75px 1fr 76px;gap:4px}}
</style><header><div><span>LINUX　/　HARMONYOS　 ·　""" + escape(run) + """</span>
<h1>正文恢复、发送与私网等待</h1><p>隔离实验与设备观测 · 本机数据 · 无外部资源</p></div></header><main>
<nav><a href="#body">正文</a><a href="#net">网络</a><a href="#trace">请求</a><a href="#device">真机</a><a href="#matrix">矩阵</a><a href="#audit">验收</a></nav>
<p class="alert">原始 WiFi 与隔离模拟单独统计，设备覆盖范围见第 07 节。已采样部分活跃对端，仍无法逐请求确认直连、DERP 或系统层 MB/s 峰值的来源。真实蜂窝另验。</p>"""


def growth_chart(versions):
    # Compare the same synthetic bytes, never stack decoded text on top of JSON.
    series = []
    for data in versions:
        text = raw = added = 0
        curve = []
        for step in data[:32]:
            if not step['complete'] or type(step['added']) is not int or step['added'] < 0:
                raise ValueError('invalid growth sample')
            added += step['added']
            for frame in step['frames']:
                if not all(type(frame[k]) is int for k in ('bytes', 'bodyBytes')) or not 0 <= frame['bodyBytes'] <= frame['bytes']:
                    raise ValueError('invalid growth counters')
                text += frame['bodyBytes']
                raw += frame['bytes']
            if added != step['sourceBytes'] or text < added+1:
                raise ValueError('growth bytes do not reconcile')
            curve.append([added+1, text, raw])
        series.append(curve)
    if [v[0] for v in series[0]] != [v[0] for v in series[1]]:
        raise ValueError('different growth workloads')
    return """<h3>累计新增正文与传输量</h3>
    <label>对照 <select id="chartVersion"><option value="both">前后同轴</option><option value="1">仅候选</option>
    <option value="0">仅基线</option></select></label>
    <label>累计至第 <input type="range" id="through" min="1" max="32" value="32"> <output id="throughLabel">32</output> 步</label>
    <div class="scroll"><svg id="growthPlot" role="img" aria-label="32 步累计有效文字、传输文字和 JSON 字节" viewBox="0 0 820 285" style="width:100%;min-width:570px"></svg></div>
    <p>黑色虚线为唯一文字，含首个问题。橙色为基线，绿色为候选。实线表示收到的文字，点线表示完整 JSON。切到单版可放大查看。</p>
    <div id="growthTotals" aria-live="polite"></div>
    <small>有效、重复占比的分母均为累计文字。JSON 其余字节包括编码、元数据与其他字段，单列且不推定为重复。仅统计下行响应体。</small>
    <script>
    (() => {
      const curves="""+json.dumps(series)+""";
      const get=id=>document.getElementById(id),svg=get('growthPlot');
      function put(tag,attrs,label){
        const node=document.createElementNS('http://www.w3.org/2000/svg',tag);
        for(const [k,v] of Object.entries(attrs))node.setAttribute(k,v);
        if(label!==undefined)node.textContent=label;
        svg.append(node);
      }
      function paint(){
        const version=get('chartVersion').value,n=Number(get('through').value);
        const ids=version==='both'?[0,1]:[Number(version)],colors=['#b64d13','#087568'];
        const max=Math.max(...ids.map(i=>curves[i][31][2])),x=i=>92+699*i/32,y=b=>244-217*b/max;
        get('throughLabel').textContent=n;svg.replaceChildren();
        for(let k=0;k<=4;k++){
          const amount=max*k/4;
          put('line',{x1:92,x2:791,y1:y(amount),y2:y(amount),stroke:'#dee7e6'});
          put('text',{x:83,y:y(amount)+5,'text-anchor':'end','font-size':14},(amount/1000).toFixed(1));
          put('text',{x:x(k*8),y:270,'text-anchor':'middle','font-size':14},k*8);
        }
        put('text',{x:5,y:14,'font-size':13},'kB');
        put('line',{x1:x(n),x2:x(n),y1:23,y2:245,stroke:'#75858c'});
        function path(i,j,c,d){
          const points=[[x(0),y(0)],...curves[i].map((v,k)=>[x(k+1),y(v[j])])];
          put('polyline',{points:points.map(v=>v.join(',')).join(' '),fill:'none',stroke:c,'stroke-width':2.7,'stroke-dasharray':d});
          put('circle',{cx:x(n),cy:y(curves[i][n-1][j]),r:4,fill:c});
        }
        for(const i of ids){path(i,2,colors[i],'2 4');path(i,1,colors[i],'none');}
        path(0,0,'#18313c','9 5');
        const list=get('growthTotals');list.replaceChildren();
        for(const i of ids){
          const [unique,body,json]=curves[i][n-1],line=document.createElement('p');
          const fmt=v=>v.toLocaleString('zh-CN')+' B',pct=v=>(v*100/body).toFixed(1)+'%';
          line.textContent=(i?'候选':'基线')+'　有效 '+fmt(unique)+'（'+pct(unique)+'）　重复 '+fmt(body-unique)+'（'+pct(body-unique)+'）　其余 '+fmt(json-body)+'　总计 '+fmt(json);
          list.append(line);
        }
      }
      get('through').oninput=paint;get('chartVersion').onchange=paint;paint();
    })();
    </script>"""


def payload(report, preflight=None):
    before, after = rows('before'), rows('final')
    gb, ga = rows('growth-base'), rows('growth-final')
    if not all((before, after, gb, ga)):
        raise ValueError('missing comparison data')
    key = lambda r: (r['points'], r['fault'], r['iteration'])
    if Counter(map(key, before)) != Counter(map(key, after)) or [r['step'] for r in ga] != list(range(1, 36)) or [r['step'] for r in gb] != list(range(1, 36)):
        raise ValueError('unpaired or incomplete data')
    good = lambda r: r['complete'] and r['copy'] and (not r['fault'] or r['dropped'])
    counts = [sum(bool(good(i)) for i in data) for data in (before,after)]
    growth = []
    for name, data in [('基线',gb),('候选',ga)]:
        fs = [f for i in data[:32] for f in i['frames']]
        amount = sum(f['bodyBytes'] for f in fs)
        growth.append([name,len(fs),data[31]['sourceBytes'],amount,sum(f['bytes'] for f in fs),
                       f"{100*(1-(data[31]['sourceBytes']+1)/amount):.1f}%",sum(i['complete'] for i in data)])
    savings = 100*(1-growth[1][3]/growth[0][3])
    third = '<div class="card">发送前核验<b>未采样</b>请检查设备证据</div>'
    if preflight and preflight[-1]=='已配对' and preflight[0]!='0 对':
        a,b = (escape(v.split(' / ')[0]) for v in preflight[1:3])
        third = ('<div class="card">WiFi · 发送前核验中位数<b>'+a+' → '+b+
                 ' ms</b>'+escape(preflight[0])+' · 五次只读请求，不含受理</div>')
    report += f"""<div class="grid"><div class="card">完整且复制模型一致<b>{counts[1]} / {len(after)}</b>基线 {counts[0]} / {len(before)}</div>
    <div class="card">32 步增长 · 文本字节降幅<b>{savings:.1f}%</b>含问题与预览，未含 HTTP 头</div>
    {third}</div><div id="body"></div>"""
    sizes = sorted(set(i['points'] for i in after))
    if any(type(item[key]) is not int for item in before+after for key in ('points','raw','requests','gzipCandidate')):
        raise ValueError('invalid size counters')
    bysize = []
    for size in sizes:
        a,b = [[i for i in data if i['points']==size] for data in (before, after)]
        x,y = [next(r for r in v if not r['fault']) for v in (a,b)]
        bysize.append([size,len(a),sum(map(good,a)),sum(map(good,b)),x['requests'],y['requests'],x['raw'],y['raw'],y['gzipCandidate']])
    report += section('01　正文的第一个缺口',"""<p>基线在最后一次详情读取返回 502 后丢掉此前连续片段，仅留下预览。新版核对版本、总长和 Unicode 游标，临时错误只补一次缺块。持续失败保留可读前缀并提供重读入口。旧网关无总长时无法识别合法游标下的过早结束。</p>"""+
                      table('条件|每版尝试|基线完整|候选完整|候选缺失',[
                          [label, len(y),sum(map(good,x)),sum(map(good,y)),len(y)-sum(map(good,y))]
                          for flag,label in [(False,'正常'),(True,'丢一次末片')]
                          for x,y in [([i for i in before if i['fault']==flag],[i for i in after if i['fault']==flag])]])+
                      block('按码点检查请求数与字节',table('码点|每版 n|前完整|后完整|前请求|后请求|前 JSON B|后 JSON B|后 gzip 候选 B',bysize)+
                            '<p>每版 n 包含正常及注入尝试。请求和字节只列正常单次值。生产 Timeline 和 ArkTS 阅读模型通过管道连接。字节为紧凑 JSON 重编码，含合成身份与目录。gzip 只做逐体试算。RCP 当前请求 identity。未包含 HTTP、TLS、隧道和线路开销。系统剪贴板、引用投递、视觉块和实际帧未测。</p>')+
                      '<h3>同一回答逐步增加，再改写中部、缩短和原样刷新</h3>'+table('版本|请求数|终态正文 B|累计文本 B|累计 JSON B|重复文本|35 步一致',growth)+
                      '<p>前 32 步每步增加 4128 字节。重复率扣除唯一问题的 1 字节和末态正文。旧版重复传整条，新版只在授权页验证前缀后续取，预览用 heldText 复用。变化时重新核对，不在日志保存内容或内容摘要。稳定刷新返回文本字节为 '+fmt(sum(f['bodyBytes'] for f in ga[-1]['frames']))+'。这说明重复传输可复现，无法推断用户实际 WiFi 峰值。</p>'+growth_chart([gb,ga]))
    return report


def losses():
    data = []
    for name in ['S2', 'S3']:
        for row in rows('loss-' + name):
            if row.get('profile') != name or 'serial_drops' not in row:
                continue
            for version, times, drops in zip(('基线', '候选'), row['serial_ms'], row['serial_drops']):
                assert len(times) == len(drops)
                for loss, label in [(False, '未观察到丢包'), (True, '观察到丢包')]:
                    samples = [ms for ms, deltas in zip(times, drops) if bool(sum(deltas)) == loss]
                    vals = numeric(samples)
                    data.append([name, version, label, len(samples), len(samples) - len(vals),
                                 median(vals) if vals else '—', max(vals) if vals else '—'])
    if not data:
        return ''
    return block('独立复测 · 按单次探测窗口丢包分组',
                 table('档位|版本|队列计数|n|失败|中位 ms|最大 ms', data, 'profiles') +
                 '<p>该批不并入上面的主对照。每次序列前后读取两条 netem 队列。统计窗口包含建立连接、预热与关闭，测量耗时仅含串行传输。分组相关性不能证明某一帧的重传代价。</p>')


def network():
    first = rows('paired')
    results, calib, traffic = [],[],[]
    for p in range(1,7):
        name = f'S{p}'
        group = [row for row in first+rows('pair-'+name) if row.get('profile')==name and 'serial_ms' in row]
        if not group:
            continue
        target = group[0]['target']
        assert all(r['target']==target and r['sizes']==group[0]['sizes'] for r in group)
        warm = numeric([v for row in group for v in row['warm']])
        new = numeric([v for row in group for v in row['new_tcp']])
        samples = [[x for row in group for x in row['serial_ms'][i]] for i in (0,1)]
        a,b = map(numeric,samples)
        if not a or not b:
            results.append([name,'无成功样本'])
            continue
        def spread(v):
            return f'{median(v):.1f} / {fmt(pct(v))}'
        delta = f'{100*(1-pct(b)/pct(a)):.1f}%' if min(len(a),len(b))>=20 else '—'
        results.append([name,str(len(samples[0]))+' / '+str(len(samples[1])),spread(a),spread(b),delta,
                        f'{min(a):.0f}–{max(a):.0f}',f'{min(b):.0f}–{max(b):.0f}',
                        str(len(samples[0])-len(a))+' / '+str(len(samples[1])-len(b))])
        changes = [sum(r['after'][i]['drops']-r['before'][i]['drops'] for r in group) for i in (0,1)]
        speeds = [median([r['size']*.008/r[direction] for r in group if type(r[direction]) in (float,int)]) for direction in ('download_ms','upload_ms')]
        calib.append([name,' / '.join(map(str,target)),len(warm),spread(warm),median(new),*speeds,' / '.join(map(str,changes))])
        traffic.append([name,*[sum(r['after'][i]['bytes']-r['before'][i]['bytes'] for r in group) for i in (0,1)],
                        *[sum(seq) for seq in group[0]['sizes']],*[len(seq) for seq in group[0]['sizes']]])
    for row in first:
        if row.get('profile')=='S7':
            calib.append(['S7',' / '.join(map(str,row['target'])),len(row['warm']),median(numeric(row['warm'])),'—','—','—','—'])
    restored = [r for r in first if r.get('profile')=='restored' and not r['qdisc']]
    cut = [r for r in first if r.get('profile')=='cut']
    note = '未验证'
    if cut and restored and cut[0].get('outage')=='TimeoutError' and numeric([cut[0]['reconnect']]):
        note = f"断流超时后 S1 新连接 {cut[0]['reconnect']} ms，清除队列后新连接 {restored[0]['new_tcp']} ms。"
    return '<div id="net"></div>'+section('02　隔离 Linux TCP · 10 万码点',
        """<p>新网络命名空间内只有 lo。每次新建 TCP 探测一次后计时，顺序传输各帧同长零字节，最后一帧读完停表。前后交替。无实际模型、HTTP、tsnet、设备或业务。中位数和最近秩 P95 单位为毫秒，不足 20 份不列 P95。</p>
        <label>网络 <select id="profile"><option value="">全部</option>"""+''.join(f'<option>S{i}</option>' for i in range(1,8))+"""</select></label>"""+
        table('档位|n 前 / 后|前 P50 / P95|后 P50 / P95|P95 降幅|前范围|后范围|失败前 / 后',results,'profiles')+
        """<p>等带宽组 S1 与 S4 的变化包含 TCP 拥塞窗口和传输等待。S2、S3 首批 10 对中候选最大值更高，保留重传长尾。补测与首批共享种子，样本非完全独立，跨档不计算优化率。</p>"""+
        block('目标与生效值 · 分方向计数',table('档位|目标 RTT / ↓ / ↑ / 丢包 %|暖 n|暖 P50 / P95|新建中位|有效 ↓|有效 ↑|丢包数 ↓ / ↑',calib,'profiles')+
              '<p>单向独立丢包，速率单位 Mbps。有效速度包含 512 KiB 请求往返、慢启动和重传，不能证明带宽上限已经跑满。S7 在一条连接上切换 50、500、150 ms，双向各加 5 ms 抖动。每段四次，仅校准，无前后性能对照。</p>'+
              table('档位|队列下行 B|队列上行 B|前负载 B|后负载 B|前串行次数|后串行次数',traffic,'profiles')+
              '<p>队列统计包含校准、并发、新连接和所有配对尝试，单次负载仅为一条请求链的响应字节。无法分摊真实线路与重传开销。</p>')+
        losses() + '<p>'+escape(note)+(' 强制终止后宿主 lo 配置相同，未发现可见持有者。' if rows('isolation')==[dict(killed=True,hostLoopbackUnchanged=True,visibleNamespaceHolders=0)] else '')+'</p>')


def trace():
    data = []
    for name in ['growth-base','growth-final']:
        data.append([[[f['mode'],round(f['start'],4),round(f['end'],4),f['bytes']] for f in r['frames']
                       if f['mode'] in ('auth','catalog','recent','body')] for r in rows(name)])
    if any(type(n) not in (int,float) or not math.isfinite(n)
           for version in data for step in version for frame in step for n in frame[1:]):
        raise ValueError('invalid frame measurements')
    return '<div id="trace"></div>'+section('03　增长请求瀑布 · 本机管道',
        """<label>版本 <select id="ver"><option value="1">候选</option><option value="0">基线</option></select></label>
        <label>步骤 <input id="step" type="number" min="1" max="35" value="32"></label>
        <label>接口 <select id="route"><option value="">全部</option><option>auth</option><option>catalog</option><option>recent</option><option>body</option></select></label>
        <div id="flow"></div><small>横轴为单次刷新内相对毫秒数。条宽含管道与解析等待。极短调用保留最小可见宽度。</small><div id="rank"></div>
        <script>const data="""+json.dumps(data).replace('<','\\u003c')+""";
        const el=id=>document.getElementById(id);
        function draw(){
        const all=data[+el('ver').value], group=all[Math.min(35,Math.max(1,Math.floor(+el('step').value)))-1];
        const end=Math.max(...group.map(f=>f[2]),.001),filter=f=>!el('route').value||el('route').value===f[0];
        el('flow').replaceChildren();
        for(const [name,start,stop,bytes] of group.filter(filter)){
          const row=document.createElement('div');row.className='track';
          const head=document.createElement('span');head.textContent=name+' '+start.toFixed(2);
          const bar=document.createElement('div');bar.className='bar';const fill=document.createElement('i');
          fill.style.marginLeft=100*start/end+'%';fill.style.width=Math.max(.5,100*(stop-start)/end)+'%';
          bar.append(fill);row.append(head,bar,bytes+' B');el('flow').append(row);
        }
        const sums=new Map();
        for(const [name,a,b,bytes] of all.flat().filter(filter)){
          const r=sums.get(name)||[0,0,0];r[0]++;r[1]+=bytes;r[2]+=b-a;sums.set(name,r);
        }
        el('rank').textContent='35 步累计　'+[...sums].sort((a,b)=>b[1][1]-a[1][1]).map(([n,[c,s,t]])=>n+'　'+c+' 次 / '+s.toLocaleString()+' B / '+t.toFixed(2)+' ms').join('　·　');
        }
        for(const id of ['step','ver','route'])el(id).oninput=draw;draw();
        el('profile').onchange=()=>document.querySelectorAll('.profiles tbody tr').forEach(r=>r.hidden=!!el('profile').value&&el('profile').value!==r.cells[0].textContent);
        </script>""")


def sending():
    data = rows('send-' + args.evidence) if args.evidence else []
    if not data:
        return ''
    attempts = Counter((r['delay'], r['iteration'], r['variant']) for r in data)
    if attempts != Counter((d, n, i) for d in (30, 200, 0) for n in range(20) for i in (0, 1)):
        raise ValueError('expected 20 send pairs per condition')
    result = []
    for delay in (30, 200, 0):
        for variant, name in enumerate(['基线', '候选']):
            sample = [r for r in data if r['variant'] == variant and r['delay'] == delay]
            def times(field):
                values = numeric([r.get(field) for r in sample if r['success']])
                if not values:
                    return '—'
                return fmt(median(values)) + ' / ' + fmt(pct(values))
            result.append([name, delay if delay else '丢回执', len(sample), sum(not r['success'] for r in sample),
                           sum(r['posts'] != 1 for r in sample), sum(r['unknown'] for r in sample),
                           median([len(r['frames']) for r in sample]), times('local'), times('pending'), times('notice')])
    return section('主聊发送 · 固定接口等待', """
        <p>与网络模拟分开。每次在内存 SQLite 新建独立合成会话，执行两次紧邻的提交动作。实际调用输入控制器、草稿登记、阅读器和回执结算。仅在适配器注入 30 或 200 ms 固定等待。零等待组让唯一的写请求丢失回执。每版每组 20 次，交替先后。</p>""" +
        table('版本|每次等待 ms|n|行为不符|写次数异常|待确认|调用中位|核对摘要|登记回调|结果回调', result) +
        """<p>时延为从首次进入提交方法起算的 P50 / P95，单位毫秒。基线没有摘要和登记回调。写次数不等于一次记异常，回执丢失时进入待确认属于正确行为。结果回调是测试适配器与本机结算完成，真实业务受理、T1、T2、T10 显示帧均未知。</p>
        <p>普通主聊串行请求由 9 次减为 6 次。省去重复的身份、目录、最近页读取。仍有一次实时核验、回执预检、写前身份和 CSRF 核验以及单次写入。摘要先于保存，登记之后才可另写下一条。回放不含工作区文件引用、真实网络、服务排队、模型或工具时间。</p>""")


def event_delivery():
    data = []
    for label in dict.fromkeys(['clean', args.evidence]):
        if not label:
            continue
        for scenario, title in [('events', '持续订阅'), ('reconnect', '终稿前断流')]:
            batch = rows('delivery-'+scenario+'-'+label)
            if not batch:
                continue
            if Counter((r['iteration'], r['lost']) for r in batch) != Counter(
                    (i, lost) for i in range(20) for lost in (True, False)):
                raise ValueError('incomplete SSE pair')
            durations = []
            dropped = 0
            for r in batch:
                if r['ok'] is not True:
                    continue
                m = r['marks']
                reconnect = scenario == 'reconnect'
                events = r['events']
                posts = [f for f in r['frames'] if f['route']=='post']
                checks = [f for f in r['frames'] if f['phase']=='check' and f['route']=='lookup']
                if not (r['scenario']==scenario and r['posts']==len(posts)==1 and
                        r['firstPoints']==15 and r['finalPoints']==73829 and len(checks)==int(r['lost'])
                        and ('receipt' in m) != r['lost'] and m['firstWindow'] <= m.get('receipt',m['notice'])
                        and r['connections']==1+int(reconnect) and r['interruptions']==int(reconnect)
                        and [e['kind'] for e in events]==['initial','first','resumed' if reconnect else 'final']
                        and r['offsetUs'][0] <= 0 <= r['offsetUs'][1]):
                    raise ValueError('invalid event or receipt evidence')
                dropped += int(r['lost'])
                durations.append([(m['firstWindow']-m['firstEmitted'])/1000,
                                  (events[2]['received']-m['finalEmitted'])/1000,
                                  (m['finalWindow']-m['finalEmitted'])/1000])
            data.append([label,title,len(batch),len(batch)-len(durations),dropped]+
                        [fmt(median(v))+' / '+fmt(pct(v)) for v in zip(*durations)])
    if not data:
        return ''
    return ('<h3>真实 HTTP 订阅 · 隔离网关</h3>'+
            table('批次|场景|n|失败|丢回执后核对|首段到阅读窗口|终稿到通知|终稿到阅读窗口',data)+
            '<p>单位为毫秒，列出中位数和 P95。首段进入阅读窗口后才向提交逻辑交付回执，丢失时只查询原登记。断流组关闭首条订阅，终稿在离线时发布，依靠重新订阅的首次通知回读。每次检查一次写入、同一归属、唯一用户行、下一条已存草稿和完整终稿。</p>'
            '<p>clean 为清理观察线程后的复跑。使用模拟桌面和临时 Unix 网关，包含订阅控制器的重连等待。未计入页面提示合并、真实模型及物理显示时间。</p>')


def delivery():
    if not (root/'delivery-revision').exists():
        return ''
    rev = (root/'delivery-revision').read_text().strip()
    if not re.fullmatch('[0-9a-f]{40}', rev):
        raise ValueError('invalid gateway version')
    phases, timeline = [], []
    def summary(values):
        return fmt(median(values))+' / '+fmt(pct(values)) if values else '—'
    for key, name in [('before', '原网关'), ('ipc', '仅分批解码'), ('final', '再跳过无指令扫描')]:
        batch = rows('delivery-'+key)
        if Counter((r['iteration'], r['lost']) for r in batch) != Counter(
                (i, lost) for i in range(20) for lost in (True, False)):
            raise ValueError('unexpected delivery group')
        valid = [r for r in batch if r['ok'] is True]
        samples = []
        for r in valid:
            m = r['marks']
            post, = [f for f in r['frames'] if f['route'] == 'post']
            first, = [f for f in r['frames'] if f['phase']=='first' and f['route']=='recent']
            lo, hi = r['offsetUs']
            checks = [f for f in r['frames'] if f['phase']=='check' and f['route']=='lookup']
            if not (lo <= 0 <= hi and r['posts']==1 and r['finalPoints']==73829 and len(checks)==int(r['lost'])
                    and post['verified'] <= post['accepted'] <= post['prepared'] and ('receipt' in m) != r['lost']):
                raise ValueError('invalid delivery observation')
            samples.append([m['finalApplied']-m['finalEmitted'],m['finalWindow']-m['finalApplied'],
                            m['finalWindow']-m['finalEmitted'],hi-lo])
            if key == 'final':
                timeline.append((r['lost'], [
                    m['claimed']-m['click'], post['start']-m['claimed'], post['received']-post['start'],
                    post['verified']-post['received'], post['accepted']-post['verified'],
                    post['prepared']-post['accepted'], post['accepted']-m['click'],
                    post['end']-post['prepared'], post['after']-post['end'],
                    m['notice']-m['click'], m['checked']-m['check'] if r['lost'] else None,
                    m['firstApplied']-m['firstEmitted'],first['prepared']-m['firstApplied'],
                    first['after']-first['prepared'],m['firstWindow']-m['firstEmitted']]))
        phases.append([name,len(batch),len(batch)-len(valid),
                       *[summary([v[i]/1000 for v in samples]) for i in range(3)],
                       max((v[3] for v in samples), default='—')])
    detail = []
    for i,label in enumerate(('提交方法到草稿登记','登记到 HTTP 调用','调用到网关开始','网关到身份检查完成',
                              '身份检查完成到模拟桌面受理','模拟受理到准备回执头','提交方法到模拟受理',
                              '准备回执头到 HTTP 读完','读完到适配器收到','提交方法到结果回调','单独只读核对',
                              '首段发布到网关应用','应用到准备首段响应头','准备响应头到适配器收到','首段发布到阅读窗口')):
        detail.append([label,*[summary([v[i]/1000 for fault,v in timeline if fault==lost and v[i] is not None])
                               for lost in (False,True)]])
    encoding = rows('delivery-encoding')
    pairs = []
    for kind,label in [('escaped','非 ASCII 转义'),('utf8','原始 UTF-8 含换行'),('prose','原始 UTF-8 无转义'),('sparse','64 KiB 一次换行')]:
        for fragment in (4093,1048576):
            group = [r for r in encoding if r['kind']==kind and r['fragment']==fragment]
            if Counter((r['version'],r['iteration']) for r in group) != Counter((v,i) for v in range(2) for i in range(20)):
                raise ValueError('incomplete decoder pairs')
            pairs.append([label,fragment,group[0]['size'],*[summary([r['ns']/1e6 for r in group if r['version']==v])
                                                           for v in range(2)]])
    gates = []
    for name in ['backend','boundaries','notes','go','harmony','desktop','paired']:
        path = root/('delivery-'+name)
        status = root/('delivery-'+name+'.rc')
        result = '未测'
        if status.exists() and path.is_file() and path.stat().st_size:
            result = '通过' if status.read_text().strip()=='0' else '失败'
        totals = []
        if path.is_file() and name in ('backend','desktop','harmony'):
            log = path.read_text(errors='replace')
            for pattern,label in [(r'Ran (\d+) tests','总计'),(r'skipped=(\d+)','跳过'),(r'ℹ tests (\d+)','总计'),
                                  (r'ℹ pass (\d+)','通过'),(r'ℹ skipped (\d+)','跳过')]:
                found = re.search(pattern,log)
                if found:
                    totals.append(label+' '+found[1])
        gates.append([name,result,'　'.join(totals)])
    deployed = root/'matepad-wifi/gateway-delivery.json'
    confirmed = deployed.is_file() and json.loads(deployed.read_text()) == dict(
        owned=True,serve443=True,funnel=False,tasksEmpty=True,instanceChanged=True,healthy=True,sameSocket=True)
    return section('隔离网关 · 从提交到终稿', '<p>Linux 网关 '+rev[:8]+'，平板端沿用上表签名包。'+
                   ('已核对无影响任务，重启后确认同一 Serve 目标和健康状态。' if confirmed else '未确认此次网关重启。')+
                   '三个版本按批测量，每批普通与丢回执各 20 次，交替先后。单位为毫秒，列出 P50 / P95，偏差区间宽度单列微秒。</p>'+
                   table('阶段|n|失败|终稿发布到应用|应用到阅读窗口|发布到阅读窗口|最大时钟区间 μs',phases)+
                   '<p>每次紧邻提交两次，核对唯一 POST、原 owner 的一次 IPC 写入和唯一用户行。回执在适配器收到后丢弃，重开草稿库仅查询。验证下一条已存文字、首段、73,829 码点终稿和整答复制。原始数据见 delivery-before、delivery-ipc、delivery-final。</p>'+
                   block('候选分段 · 两组各 20 次',table('区间 ms|正常|丢回执',detail)+
                         '<p>临时 Unix 网关，模拟 Serve 来源、设备绑定和桌面成功响应。跨进程时钟按请求区间求交。核对后才人工触发首段并主动刷新，不计算模型与工具时延。结果回调含夹具写入下一条草稿的开销。此处没有 ArkUI 绘制、SSE 通知和真实业务受理时间。</p>')+
                   event_delivery()+
                   block('独立解码器 · 每行 20 对',table('内容|分片上限 B|帧 B|原版 ms|分批 ms',pairs)+
                         '<p>两版交替，固定合成字节，预热各一次。第一版分批解码在稀疏换行样本上多扫了一遍长段落，已加近邻转义判断，保留初版数据 delivery-first-encoding。计时止于流式解码返回，另验摘要、原文和预览。没有转义的正文仅用于检查原有路径。</p>')+
                   block('网关增量回归',table('检查|状态|统计',gates)))


def supplement():
    if not args.evidence:
        return ''
    tag = args.evidence
    def passed(key):
        rc = root / (key+'.rc')
        return rc.is_file() and rc.read_text().strip() == '0'
    def nonnegative(row, keys):
        return all(type(row[key]) is int and row[key] >= 0 for key in keys.split())

    pictures = rows('pictures-'+tag)
    restarts = rows('restart-'+tag)
    competition = rows('competition')
    if not (pictures or restarts or competition):
        return ''
    html = ''
    if pictures:
        expected = Counter((count, repeat, variant) for count in (1, 10, 50)
                           for repeat in ([True] if count == 1 else [True, False]) for variant in (0, 1))
        if not passed('pictures-'+tag) or Counter((r['count'], r['repeat'], r['variant']) for r in pictures) != expected:
            raise ValueError('missing image comparison')
        groups = {}
        for r in pictures:
            if (type(r['repeat']) is not bool or not nonnegative(r, 'variant count opens full validations checks bytes peak entries misses')
                    or r['opens'] != (10 if r['count'] == 1 else 2*r['count'])
                    or r['full']+r['validations'] != r['opens'] or r['checks'] != r['opens']):
                raise ValueError('invalid picture counters')
            groups[r['count'], r['repeat'], r['variant']] = r
        metrics = []
        for (count, repeat, variant), item in groups.items():
            if variant:
                continue
            other = groups[count, repeat, 1]
            metrics.append([count, '同图' if repeat else '各异', item['opens'], item['full'], other['full'],
                            other['validations'], item['bytes'], other['bytes'], other['entries'], other['peak'], other['misses']])
        html += '<h3>图片 · 顺序打开后原路返回</h3>'+table(
            '图数|内容|每版打开|前 200|后 200|后 304|前字节|后字节|最多项|最大缓存 B|有效时重取', metrics)
        html += """<p>PNG、JPEG 和 WebP 均在本机生成并校验。单图连开十次，其余按正序和逆序各一次。每次使用新的预览阅读器，共用工作台绑定，每次验证返回的全部字节。50 张各异图片超过内存容量。表中最大缓存仅计算内存保留的编码字节，不含解码、磁盘、临时副本和页面。</p>
        <p>这些是合成 HTTP 适配器返回的响应体。设备静态图片另表列出。不能用这里的字节数解释实际 WiFi 峰值。</p>"""
    if restarts:
        if (not passed('restart-'+tag) or [r['n'] for r in restarts] != list(range(40))
                or any([r['dials'], r['observed'], r['invalidations'], r['open']] != [2, 2, 1, 0] for r in restarts)):
            raise ValueError('incomplete reconnect sequence')
        times = numeric([r['recovery'] for r in restarts])
        if len(times) != 40 or min(times) < 0:
            raise ValueError('invalid reconnect times')
        html += '<h3>专用服务重启 · SSE</h3>'+table('n|重连 P50 ms|P95 ms|最大 ms|残留连接', [
            [len(times), median(times), pct(times), max(times), sum(r['open'] for r in restarts)]])
        html += """<p>本机 Unix 套接字在首个心跳后中断半个事件，关闭监听并重建。计时至新连接收到第一次有效更新，包含 250 ms 重连计时器。每次只收到一个有效提示，前一个连接的迟到回调被拒绝。采用原生订阅状态机与分帧器，未测完整身份复核、网络、重新拉取或绘制。</p>
        <p>首轮夹具在套接字关闭通知到达前就检查清理，失败记录保存在 restart-fixture-early.log。上表只列逐一等待关闭通知后的完整重测。</p>"""
    if competition:
        by_profile = {r.get('profile'): r for r in competition}
        if not passed('competition') or by_profile.get('restored', {}).get('qdisc') != []:
            raise ValueError('contention calibration not restored')
        metrics = []
        for name in ['S1', 'S4']:
            trials = by_profile[name]['contention']
            if Counter((r['iteration'], r['busy']) for r in trials) != Counter((i, b) for i in range(20) for b in (True, False)):
                raise ValueError('unpaired contention samples')
            for busy in (False, True):
                sample = [r for r in trials if r['busy'] == busy]
                values = numeric([r.get('small') for r in sample])
                overlap = numeric([r.get('overlap') for r in sample])
                metrics.append([name, '并发下载' if busy else '单独', len(sample), len(sample)-len(values),
                                median(values) if values else '—', pct(values), max(values) if values else '—',
                                sum(v > 0 for v in overlap) if busy else '—'])
        html += '<h3>同带宽 · 另一个连接下载 1 MiB</h3>'+table('档位|条件|n|失败|P50 ms|P95 ms|最大 ms|实际重叠次数', metrics)
        html += """<p>独立 Linux 命名空间，两个暖 TCP 连接。收到大响应第一个字节后启动 512 B 上行、256 B 下行的小请求。各档交替先后。重叠按用户态收发区间计算。未经过设备调度、CONNECT、Serve 或业务客户端。</p>"""
    disk = 'disk-'+tag
    if passed(disk) and re.search(r'(?m)^[^\n]*pass 1$', (root/disk).read_text()):
        html += """<h3>本地归档空间不足</h3><p>通过。内存 SQLite 限制页数后，草稿替换和正文覆盖分别触发 SQLITE_FULL。先前正文、草稿、附件引用、待确认记录及修订号均未改变，完整性检查通过。恢复页数并重新初始化后显式写入成功。没有填满真实磁盘，未测系统级低存储提示。</p>"""
    if passed('go-race-'+tag):
        html += '<p>Go 隧道竞态检查通过，连续三轮。详见 go-race-'+tag+'。</p>'
    return section('图片、断流、并发与存储故障', html)


def gateway_resources(tag):
    if not tag or not re.fullmatch('[a-zA-Z0-9_-]{1,48}', tag):
        return ''
    key = 'gateway-resources-'+tag
    data = rows(key)
    if not data:
        return ''
    fields = {'rss_kib':'RSS KiB', 'threads':'线程', 'fds':'文件描述符', 'sockets':'套接字'}
    for i,r in enumerate(data):
        if (any(type(r.get(k)) is not int or r[k]<0 for k in [*fields,'elapsed_ms','cpu_ms'])
                or r['sockets']>r['fds'] or (i and (r['elapsed_ms']<=data[i-1]['elapsed_ms']
                or r['cpu_ms']<data[i-1]['cpu_ms']))):
            raise ValueError('invalid process counts')
    stats = []
    for name,label in fields.items():
        values = [r[name] for r in data]
        stats.append([label,values[0],min(values),median(values),max(values),values[-1]])
    rc = root/(key+'.rc')
    outcome = '正常结束' if rc.is_file() and rc.read_text().strip()=='0' else '未确认结束'
    return ('<h3>Linux 网关进程 · '+outcome+'</h3><p>同一进程 '+str(len(data))+' 次被动采样，跨度 '+
            fmt((data[-1]['elapsed_ms']-data[0]['elapsed_ms'])/1000)+' 秒，累计 CPU '+
            fmt(data[-1]['cpu_ms']-data[0]['cpu_ms'])+' 毫秒。全进程含其他请求。套接字计入文件描述符，'
            '不同字段并非原子快照。采样间的瞬时峰值与是否存在长期泄漏仍未知。</p>'+
            table('指标|起点|最小|中位|最大|末次',stats))


def bench():
    overhead, soak = rows('overhead'), rows('soak')
    results = []
    for flag in [False, True]:
        sample = [row['elapsed'] for row in overhead if row['detail']==flag]
        if sample:
            results.append(['Linux 请求', '详细' if flag else '关闭', len(sample), round(median(sample),4),round(pct(sample),4) if len(sample)>=20 else '—',round(max(sample),4)])
    for level in range(3):
        sample = [row['elapsed']/2500 for row in soak if row['level']==level]
        if sample:
            results.append(['Node 模拟每次', ['关闭','轻量','详细'][level],len(sample),round(median(sample),5),'—',round(max(sample),5)])
    meta = ''
    if soak:
        meta = '，'.join(f"{field} {min(r[field] for r in soak):,}–{max(r[field] for r in soak):,}" for field in ('heap','rss','fds','threads','open'))
        meta = f"累计 {soak[-1]['observed']:,} 个分片事件。"+meta+'。堆和 RSS 单位为字节，open 为每轮结束存活模拟请求数。'
    return section('04　诊断开销与资源观察',table('环境|模式|批数|中位 ms|P95 ms|最大 ms',results)+
                   '<p>Unix 套接字每次新连，预热 5 对后随机交替。Node 注入内存 RCP，每批 2500 次请求与分片解析，批间显式 GC。'+meta+
                   '短时测试无法验证设备长期内存、温度和长帧。模型等待与工具耗时没有实机采样。</p>'+
                   gateway_resources(args.evidence))


def manifest():
    result = []
    for label,rev,hap in [('基线',args.base,args.base_hap),('候选 ' + (args.evidence or ''),args.candidate,args.hap)]:
        if not re.fullmatch('[0-9a-f]{7,40}',rev):
            raise ValueError('expected Git hash')
        result.append([label,rev,sha256(hap.read_bytes()).hexdigest() if hap else '未提供'])
    tests = []
    tag = args.evidence
    if tag:
        if not re.fullmatch(r'[a-zA-Z0-9_-]{1,48}', tag):
            raise ValueError('invalid evidence suffix')
        revision = (root / ('revision-' + tag)).read_text().strip()
        if not re.fullmatch('[0-9a-f]{40}', revision) or not revision.startswith(args.candidate):
            raise ValueError('evidence belongs to a different revision')
    for key in ['backend','desktop','harmony','check','build','go','boundaries','notes','reading']:
        name = key + '-' + tag if tag else key
        rc = root / (name+'.rc')
        log = root / name
        state = '未测' if not tag or not rc.exists() or not log.is_file() or not log.stat().st_size else (
            '通过' if rc.read_text().strip()=='0' else '失败')
        values = []
        if tag and log.exists():
            txt = log.read_text(errors='replace')
            for pat,label in [(r'Ran (\d+) tests','总计'),(r'ℹ tests (\d+)','总计'),(r'ℹ pass (\d+)','通过'),
                              (r'skipped=(\d+)','跳过'),(r'ℹ skipped (\d+)','跳过'),(r'ok: (\d+) note','笔记')]:
                match = re.search(pat,txt)
                if match:
                    values.append(label+' '+match[1])
        tests.append([name,state,'　'.join(values)])
    reading = []
    for label, file in [('基线', 'base-reading')] + ([('候选', 'reading-'+tag)] if tag else []):
        path = root / file
        if not path.exists():
            continue
        for row in (json.loads(line) for line in path.read_text().splitlines() if line.startswith('{')):
            if 'size' in row:
                reading.append([label,row['size'],row['first']['n'],row['first']['p50'],row['first']['p95'],
                                row['paragraphs']['total']['p95'],row['openCode']['total']['p95']])
    return section('05　版本与回归',table('构建|源码提交|签名调试包 SHA-256',result)+
                   '<p>版本号保持不变。构建校验包含证书、profile、资源与原生模块。此表只对应标出的构建。后续网关检查单列，回归工具构建的普通包、测量包及恢复状态见第 07 节。Node 总集与鸿蒙集有重叠，不能相加。后端 source-only 未执行 Swift 和 Windows 原生夹具。</p>'+
                   table('本地证据文件|状态|统计',tests)+gateway_checks()+
                   (block('本机阅读投影 · Node 毫秒',
                         table('版本|消息|首屏 n|首屏 P50|首屏 P95|段落 P95|代码 P95',reading)+
                         '<p>每个规模预热 8 轮，段落和代码各 720 次。单次运行易受 CPU 调度与 GC 影响，不能换算为真机帧耗时。</p>') if reading else ''))


def device_profiles():
    data = rows('matepad-wifi/profiles')
    if not data:
        return ''
    targets = {'W0':'原始', 'S1':'30 / 300 / 50 / 0', 'S2':'60 / 100 / 30 / 0.1',
               'S3':'100 / 50 / 10 / 0.3', 'S4':'200 / 300 / 50 / 0', 'S5':'250 / 20 / 10 / 0.5',
               'S6':'400 / 10 / 5 / 1', 'S7':'50 → 500 → 150'}
    sections = []
    for label in ('lab2','lab3'):
        batch = [row for row in data if row['label']==label]
        if not batch:
            continue
        digest = (root/('hap-'+label)).read_text().strip()
        if not re.fullmatch('[a-f0-9]{64}',digest):
            raise ValueError('unverified test build')
        results, comparison, loss, wave = [], [], [], []
        for run in batch:
            phase, base, items = run['phase'], run['base'], run['samples']
            if phase not in targets or type(base)!=int or not 0<=base<=3100 or not 1<=len(items)<=32:
                raise ValueError('invalid test group')
            for item in items:
                n = {'ip':6, 'switch':2, 'dials':3}.get(item[0],6)
                if (len(item)!=n+1 or any(type(v)!=int or not -1<=v<=10**9 for v in item[1:]) or
                        item[0] not in ('cold','warm','up','down','reopen','parallel','race','abort','held',
                                        'offline','ip','dials','switch')):
                    raise ValueError('unknown test sample')
            def select(k):
                return [r for r in items if r[0]==k]
            def success(k):
                return [r for r in select(k) if r[3]==200]
            def ms(k):
                group = success(k)
                return group[0][2] if group else '—'
            def rate(k):
                duration = ms(k)
                return (262144 if k=='up' else 491666)*.008/duration if type(duration)==int and duration>0 else '—'
            ip = select('ip')
            if phase!='W0' and (len(ip)!=1 or not ip[0][1] or not ip[0][4]):
                raise ValueError('missing virtual interface counters')
            if ip:
                _,u,ud,ub,d,dd,db = ip[0]
                if not 0<=ud<=u or not 0<=dd<=d:
                    raise ValueError('impossible drop count')
                loss.append([phase,f'{ud} / {u}',f'{dd} / {d}',ub,db,*next((v[1:] for v in select('dials')),['—']*3)])
            warm = [r[2] for r in success('warm')]
            failed = sum(r[3]!=200 for r in items if r[0] not in ('switch','ip','dials','abort','offline','held'))
            results.append([phase,targets[phase],base if ip else '—',len(warm),failed,
                            median(warm) if warm else '—',f'{min(warm)}–{max(warm)}' if warm else '—',
                            ms('cold'),ms('reopen'),rate('down'),rate('up')])
            parallel = success('parallel')
            if len(parallel)==3 and len(warm)>=3:
                serial = success('warm')[:3]
                comparison.append([phase,serial[-1][1]+serial[-1][2]-serial[0][1],
                                   max(r[1]+r[2] for r in parallel)-min(r[1] for r in parallel),
                                   ms('race'),ms('down')])
            if phase=='S7':
                wave.append([phase,' / '.join(str(median(warm[j:j+4])) for j in (0,4,8) if warm[j:j+4]),
                             ' / '.join(str(r[1]) for r in select('switch')),
                             *[next((r[3] for r in select(k)),'—') for k in ('abort','offline','held','reopen')]])
        sections.append(block(label+' · '+str(len(batch))+' 组 · '+('首次校准' if label=='lab2' else '校正复测'),
             '<p>签名测量包 SHA-256　<code>'+digest+'</code></p>'+
             table('档位|目标 RTT / 下 / 上 / 丢包 %|扣除 ms|暖 n|失败|暖中位 ms|暖范围|首次 ms|重建 ms|下行 Mbps|上行 Mbps',results)+
             table('档位|上行丢 / 包|下行丢 / 包|上行 IP B|下行 IP B|拨号|拒绝|切断',loss)+
             table('档位|串行三次 ms|并行三次 ms|下载竞争小请求 ms|独立下载 ms',comparison)+
             table('波动|分段暖中位 ms|切换时刻 ms|切断中|即时离线|持续离线|恢复',wave)))
    installs = rows('matepad-wifi/installation')
    restored = bool(installs and installs[-1].get('label') == args.evidence and installs[-1].get('success') and
                    any(r.get('label') == args.evidence and r.get('controlsRemoved') is True and r.get('disabled') is True and
                        r.get('editor') is True for r in rows('matepad-wifi/restored')))
    return ('<h3>平板专用连接 · W0 与 S1–S7</h3><p>独立测量包通过 RCP、原有 CONNECT 目标限制、tsnet、Serve 和网关。'
            'W0 不加模拟跳段。其余档在设备内额外串接虚拟 TCP，双向独立限速、延迟和丢包。'
            '暖请求为固定 56 B 响应的应用等待，含调度。每轮列原始结果，不能等同线路 RTT。'
            '固定 491666 B 下载与 262144 B 空集合查询上传各取第一次，速率包含往返和拥塞控制，不能视为链路容量。'
            '专用连接的 IP 计数包含头部和重传，与真实无线字节分开。S7 按每四次暖请求切换，末段后中断。'
            '状态 0 表示没有可用响应，离线注入单列。未在这些档位运行全部业务或真实蜂窝。</p>'+
            ''.join(sections)+'<p>'+('已覆盖回常规候选包并检查测试入口移除、诊断关闭及输入框。' if restored else '尚未核对常规包恢复。')+'</p>')


def device_clicks():
    data = rows('matepad-wifi/clicks')
    errors = rows('matepad-wifi/click-errors')
    if not data and not errors:
        return ''
    groups, stages, builds = [], [], []
    labels = [('lab9','基线'),('lab8','候选')]
    if any(r.get('label') not in dict(labels) for r in data+errors):
        raise ValueError('unknown staged send build')
    for tag, label in labels:
        events = [r for r in data if r.get('label')==tag]
        if not events and not any(r['label']==tag for r in errors):
            continue
        digest = (root / ('hap-'+tag)).read_text().strip()
        source = (root / ('revision-'+tag)).read_text().strip()
        if not re.fullmatch('[a-f0-9]{64}',digest) or not re.fullmatch('[a-f0-9]{40}',source):
            raise ValueError('invalid staged fingerprint')
        builds.append([label,tag,source[:8],digest])
        for row in events:
            marks = row['marks']
            if (len(marks)!=11 or any(type(v)!=int or not -1<=v<120000 for v in marks) or marks[0]!=0
                    or row['delay'] not in (30,200) or type(row['lost'])!=bool
                    or any(type(row[k])!=int for k in ['calls','status','posts','iteration'])):
                raise ValueError('bad local send sample')
            present = [marks[k] for k in range(5,11) if marks[k]>=0]
            if present!=sorted(present) or (row['lost'] and marks[9]>=0):
                raise ValueError('inconsistent mock receipt order')
        for delay,lost in [(30,False),(200,False),(30,True)]:
            batch = [r for r in events if r['delay']==delay and r['lost']==lost]
            timeouts = sum(r.get('label')==tag and r.get('delay')==delay and r.get('lost')==lost for r in errors)
            if not batch and not timeouts:
                continue
            expected = 2 if lost else 1
            ok = [r for r in batch if r['status']==expected and r['posts']==1]
            def stats(index):
                values = [r['marks'][index] for r in ok if r['marks'][index]>=0]
                return f'{fmt(median(values))} / {fmt(pct(values))} ({len(values)})' if values else '未观测'
            name = label + ' · ' + ('丢回执' if lost else str(delay)+' ms')
            groups.append([name,len(batch)+timeouts,len(ok),timeouts,
                           sum(max(0,r['posts']-1) for r in batch),median(r['calls'] for r in batch) if batch else '—',
                           stats(1),stats(2),stats(3),stats(4)])
            stages.append([name,*[stats(k) for k in range(5,11)]])
    return ('<h3>真实点击与反馈 · 封闭发送夹具</h3>'
            '<p>同一平板，独立签名测量包。以实际发送按钮 onClick 为零点，消息状态和摘要分别取首个九成可见事件及随后渲染空闲回调。'
            '后者可能被推迟。没有物理屏幕扫描时间，未观测不得算零。每格为 P50 / P95 毫秒及有效次数，少于 20 次不报 P95。</p>'+
            table('构建与等待|尝试|预期结算|超时|多余写入|调用数中位|状态可见|摘要可见|状态渲染后|摘要渲染后',groups)+
            block('同次点击的发送阶段与包指纹',table('条件|首次调用|预检完成|写调用|模拟受理|模拟回执|结算',stages)+
                  table('版本|包|来源|SHA-256',builds))+
            '<p>原生编辑器、草稿 CAS 与消息命令使用生产代码，独立内存 RDB。普通样本预期受理，丢回执预期待确认。'
            '每次适配器等待 30 或 200 毫秒，模拟写入只校验固定文本、目标、送达号和合成令牌。无真实网络、业务客户端、模型与工具。'
            '两包分批测量，等待顺序交换。基线缺少这两个状态控件，无法从空白项推断按钮没有按压动效。'
            '本实验与真实 W0 及 S1–S7 分开。详见 matepad-wifi/clicks.jsonl。</p>')


def prefix_layout():
    records = rows('matepad-wifi/quiet-stages')
    if not records:
        return ''
    summaries = []
    for run in records:
        label = run['label']
        phases = run['rows']
        if not re.fullmatch('lab[0-9]+',label) or not run['clean']:
            raise ValueError('unverified phase batch')
        batch, = [r for r in rows('matepad-wifi/quiet-ui') if r['label']==label]
        if len(phases)!=12 or len(batch['rows'])!=12 or not batch['clean']:
            raise ValueError('missing phase samples')
        samples = []
        for i, (ui, phase) in enumerate(zip(batch['rows'],phases)):
            if (len(phase)!=6 or any(type(t)!=int or t < -1 or t>100000 for t in phase)
                    or i!=phase[0] or i!=ui[0]):
                raise ValueError('phase identity')
            if i>=10:
                continue
            _, partial, scheduled, fired, returned, updated = phase
            if not (0<=scheduled<=fired<=returned<=updated<=ui[8]<=ui[9] and partial>=0
                    and ui[1:8]==[1,1,3,0,2,65537,1]):
                raise ValueError('invalid phase timing or incomplete readback')
            samples.append([partial,scheduled,fired-scheduled,returned-fired,updated-returned,ui[8]-updated,ui[8],ui[9]])
        summaries.append([label,len(samples)]+[median(values) for values in zip(*samples)]+
                         ['未触发' if phases[11][3]<0 else '进入回调'])
    return ('<h3>长前缀布局 · 设备单调时钟中位数，毫秒</h3>'+
            table('包|n|未完整提示可见|定时器登记|等待至触发|重读返回|更新列表|更新至末段|末段可见|帧回调|提前离开',summaries)+
            '<p>同一份合成前缀，lab22 单控件排版，lab23 沿空行按需显示。计时从请求挂载页面开始。'
            '未完整提示可见、登记、末段可见与帧回调为相对起点的时刻，其余各段为耗时。各列中位数不可直接相加。'
            '重读为封闭传输，含事件循环调度。每批另有持续失败和提前离开各一次，均不并入成功耗时。'
            '旧版提前离开时定时回调已进入，末块请求仍为两次。'
            '无空行长段、含附件的行仍走原布局。分组间连续选字受列表边界限制。详见 quiet-stages.jsonl。</p>')


def device_quiet():
    data = rows('matepad-wifi/quiet-ui')
    if not data:
        return ''
    groups = []
    for run in data:
        label = run['label']
        if not re.fullmatch(r'lab[0-9]+',label):
            raise ValueError('invalid quiet build')
        version = (root/('revision-'+label)).read_text().strip()
        digest = (root/('hap-'+label)).read_text().strip()
        if not re.fullmatch('[a-f0-9]{40}',version) or not re.fullmatch('[a-f0-9]{64}',digest):
            raise ValueError('missing quiet provenance')
        samples = run['rows']
        if any(len(row)!=10 or any(type(x)!=int or x < -1 or x>10**7 for x in row) for row in samples):
            raise ValueError('invalid quiet data')
        if [row[0] for row in samples]!=list(range(len(samples))) or len(samples)>12:
            raise ValueError('missing or repeated quiet case')
        if run['failed'] or run['noPage'] or not run['clean'] or len(samples)!=12:
            groups.append([label,version[:8],'中止，保留 '+str(len(samples))+' 条','—','—','—','—','—','—'])
            continue
        first = samples[:10]
        if any(r[1:3]!=[1,1] or r[4]!=0 for r in samples):
            raise ValueError('bad prefix, duplicate first chunk or unexpected request')
        if any(r[6:]!=[0,0,-1,-1] for r in samples[10:]):
            raise ValueError('published a partial answer')
        ok = [r for r in first if r[6:8]==[65537,1] and 0<=r[8]<=r[9]]
        groups.append([label,version[:8],str(len(ok))+'/10',10-len(ok),
                       median(r[3] for r in first),median(r[8] for r in ok) if ok else '—',
                       median(r[9] for r in ok) if ok else '—',samples[10][3],samples[11][3]])
    return ('<h3>真机 · 连续两次丢末块，终稿无新事件</h3>'+
            table('包|源码|全文、读回和末段可见|超时或未通过|末块请求中位|可见中位 ms|帧回调中位 ms|持续失败请求|离开请求',groups)+
            '<p>同一 65,537 码点样本，首块只读一次。最后一码点连续两次返回 502，之后允许成功。'
            '计时从请求挂载原生阅读页到末段可见及后续帧空闲回调，包含 600 毫秒补读等待。每次观察约 1,800 毫秒，十次不报 P95。'
            '同一来源版本下，旧版没有再请求，新版只续缺失部分并更新启动候选。持续失败和提前离开各单测一次。'
            'lab19 在空答复摘要处中止，排除整轮。封闭传输和内存库不代表真实网络、物理显示或进程重启。见 quiet-ui.jsonl。</p>')


def device_body():
    data = rows('matepad-wifi/body-ui')
    if not data:
        return ''
    results = []
    labels = {'short-head':'短文开头','short-tail':'短文末尾','short-copy':'短文复制','short-quote':'短文引用',
              'partial':'缺末块','partial-tail':'缺口提示','repaired':'补读','long-head':'长文开头',
              'long-tail':'长文末尾','long-copy':'长文复制','long-quote':'长文引用',
              'long-attempt':'长文首次','retry-attempt':'长文重试'}
    fingerprints = []
    for tag in ('lab6','lab7'):
        if not any(item['label']==tag for item in data):
            continue
        digest = (root/('hap-'+tag)).read_text().strip()
        if not re.fullmatch('[a-f0-9]{64}',digest):
            raise ValueError('invalid body package hash')
        fingerprints.append([tag,digest])
        for item in (r for r in data if r['label']==tag):
            record = item['signals']
            if not re.fullmatch(r'BODY1,(?:[0-9]+,){7}[0-9.]+,(?:[0-9]+,[0-9]+,)?C-?[0-9]+,Q-?[0-9]+,END',record):
                raise ValueError('invalid body sample')
            fields = record.split(',')
            size, observed, partial, start, hashed, answer, blocks = map(int,fields[1:8])
            copy, quote = [int(v[1:]) for v in fields[-3:-1]]
            marks = [key for key in ['LABHEAD','LABTAIL','复制答复','重新读取正文'] if any(
                0 <= x < 1600 and 660 <= y < 1650 and w>0 and 0<h<1000 for x,y,w,h in item['boxes'][key])]
            results.append([tag,labels[item['phase']]+(' · 重测' if item.get('repeat') else ''),size,
                            observed,fields[9] if len(fields)==14 else '—',fields[8],start,blocks,
                            '完整' if not partial and hashed==answer==1 and observed==size else '部分',
                            copy or '—',quote or '—','、'.join(marks) or '—'])
    return ('<h3>真机正文与整篇操作 · 独立测量页</h3><p>Linux 的 Timeline 和 sync 生成固定帧，再由真机上的 ReadingPage、ReadingWindow 和 ReadingMessage 处理。'
            'lab6 的数组枚举把 2484 个码点的预览计为 2852 项，长度校验未通过。lab7 逐个识别代理对，6001 码点的正文仍被数组枚举为 6906 项。'
            '故意缺失最后一个码点时，保留 65536 个码点，整篇操作不可用。点击重新读取后只请求 65536，完整消息按 224 块排版。</p>'+
            block('查看原始阶段与指纹',table('包|阶段|应有码点|当时计数|数组长度|请求偏移|保留位置|排版块|正文|复制|引用|窗口内控件',results)+
                  table('测量包|SHA-256',fingerprints))+
            '<p>两份样本均在复制和引用的操作出口用 SHA-256 匹配原文，数值为校验通过的码点数。首尾标记由控件树坐标核对，不能当显示帧。'
            '仅使用合成帧，没有改写系统剪贴板或真实草稿。lab6 重测来自重复覆盖同一包的记录，按安装记录归类。'
            '此实验不包含实际网络、在线身份核验或用户原始消息。详见 matepad-wifi/body-ui.jsonl。</p>')


def device_streams(matrix):
    data = rows('matepad-wifi/stream-pairs')
    wake = []
    for batch in rows('matepad-wifi/stream-resume'):
        tag = batch['label']
        if not re.fullmatch('cand[0-9]+', tag):
            raise ValueError('invalid resume sample')
        for op in batch['operations'].values():
            if op['kind'] != 'stream':
                continue
            times = dict(op['relative_ms'])
            reads = [r for r in op['requests'] if r['route'] in ('auth','sessions')]
            tls = [r['rcp_ms'][2] for r in reads if r.get('rcp_ms')]
            wake.append([tag, len(reads), sum(r['bytes'] for r in reads if r['route']=='sessions'),
                         sum(n>0 for n in tls) if len(tls)==len(reads) else '—',
                         times.get('subscribeStart','—'), times.get('firstBytes','—')])
    if not data and not wake:
        return ''
    sections = []
    for tag in sorted({r['label'] for r in data}):
        if not re.fullmatch('lab[0-9]+', tag):
            raise ValueError('invalid stream tag')
        rev = (root/('revision-'+tag)).read_text().strip()
        digest = (root/('hap-'+tag)).read_text().strip()
        if not re.fullmatch('[a-f0-9]{40}', rev) or not re.fullmatch('[a-f0-9]{64}', digest):
            raise ValueError('invalid stream provenance')
        normal, faults, missing, counts = [], [], [], []
        for phase in ['W0','S1','S2','S3','S4','S5','S6','S7']:
            batches = [b for b in data if b['label']==tag and b['phase']==phase]
            if not batches:
                continue
            warm, groups = [], []
            for repeat, batch in enumerate(batches,1):
                attempts = {}
                for row in batch['samples']:
                    if row[0]=='warm' and row[3]==200:
                        warm.extend(numeric([row[2]]))
                    if row[0]!='stream':
                        continue
                    if len(row)!=17 or any(type(x) is not int or not -3<=x<=10**9 for x in row[1:]) or row[2] not in range(3):
                        raise ValueError('invalid stream row')
                    if row[1]==-1:
                        faults.append([phase,repeat,row[3],row[7],row[15],row[16],row[8],row[13],row[14]])
                        continue
                    group = attempts.setdefault(row[1],{})
                    if row[1]<0 or row[2] in group:
                        raise ValueError('duplicate stream strategy')
                    group[row[2]]=row
                    if row[3]!=1 or row[14] or row[8]!=2 or row[13]!=1:
                        missing.append([phase,repeat,row[1]+1,row[2],row[3],row[4],row[7],row[8],row[13],row[14]])
                groups.extend(attempts.values())
            valid = [g for g in groups if len(g)==3 and all(r[3]==1 for r in g.values())]
            def compare(field, aggregate=median):
                if not valid:
                    return '—'
                return ' / '.join(fmt(aggregate([g[i][field] for g in valid])) for i in range(3))
            def tally(failures_only):
                return ' / '.join(str(sum(i in g and (not failures_only or g[i][3]!=1) for g in groups)) for i in range(3))
            saved = [g[0][7]-g[2][7] for g in valid]
            normal.append([phase,median(warm) if warm else '—',tally(False),tally(True),len(valid),
                           compare(5),compare(7),compare(7,pct),median(saved) if saved else '—',
                           f'{min(saved)} … {max(saved)}' if saved else '—'])
            counts.append([phase,compare(8),compare(9),compare(10),compare(11),compare(12),compare(13),compare(6)])
            if groups:
                matrix.setdefault(phase,{})['订阅至有效提示'] = [
                    ' / '.join(str(sum(i in g for g in groups)) for i in (0,2)),
                    *[f'{fmt(median(v))} / {fmt(pct(v))}' if v else '—'
                      for v in [[g[i][7] for g in valid] for i in (0,2)]],
                    tag+' 整页分开与成员复用，三种策略配对',
                    ' / '.join(str(sum(i in g and g[i][3]!=1 for g in groups)) for i in (0,2)),
                    '有失败或缺组' if len(groups)!=len(valid) else '已采样']
            recovered = [r for r in faults if r[0]==phase]
            if recovered:
                elapsed = [r[5] for r in recovered if r[2]==1 and r[5]>=0]
                matrix.setdefault(phase,{})['网络重连'] = ['未测 / '+str(len(recovered)), '未测',
                    f'{fmt(median(elapsed))} / {fmt(pct(elapsed))}' if elapsed else '—',
                    tag+' 断开至自动重订阅收到变更', '未测 / '+str(len(recovered)-len(elapsed)),
                    '有失败' if len(elapsed)<len(recovered) else '仅候选']
        sections.append(block(tag+' · 三种订阅准备方式 · '+rev[:8],
            '<p>SHA-256　<code>'+digest+'</code></p>'+
            table('网络|暖校准|尝试|失败|完整组|准备中位|变更中位|变更 P95|节省中位|节省范围',normal)+
            table('网络|短 GET|身份 B|目录 B|短请求 TLS|成员投影|订阅 POST|首个完整帧 ms',counts)+
            (table('网络|批次|结果|初始变更 ms|断流至重拨 ms|断流至新变更 ms|短 GET|订阅 POST|失效提示',faults) if faults else '')+
            (table('网络|批次|异常组|策略|结果|耗时|有效变更|短 GET|订阅 POST|失效提示',missing) if missing else '')))
    return ('<h3>真机订阅 · 断流后自动重连</h3>'+
            '<p>先列普通包原始 WiFi 前后台恢复。详细档记录从拨号开始到发起订阅、收到首批字节的时间。首字节可能只是心跳。每版三例，不据此推断速度变化。</p>'+
            table('普通包|短 GET|目录 B|短请求 TLS|准备 ms|首字节 ms',wake)+
            '<p>下方每组按顺序轮换三种策略，表内固定为整页分开连接、成员分开连接、成员复用连接。异常表保留出现暂时失效后最终成功的样本。'
            '只在准备阶段复用。每次都重新核对身份、当前成员和目录。独立 POST 只订阅钉住的本机测试会话。'
            '统计从启动订阅到首个有效变更提示的毫秒数，不以心跳或首字节代替。暖校准为同批开始时的小响应。'
            '时延比较只取三种策略均成功的组。节省按同组第一种减第三种，负数代表变慢。</p>'
            '<p>S7 额外在首个变更后切断并立即恢复专用链路，等待原生控制器自动重拨和新变更。'
            '结果 1 为成功，0 为未获事件或超时，负值为拒绝、取消或注入失败。'
            '这是订阅重新建立的证据，后续权威正文读取和上屏另计。没有对真实会话提交消息或模拟真实中继。</p>'+''.join(sections))


def device_sessions(matrix):
    data = rows('matepad-wifi/session-pairs')
    if not data:
        return ''
    tables = []
    for tag in sorted({r['label'] for r in data}):
        if not re.fullmatch(r'lab[0-9]+',tag):
            raise ValueError('invalid session build')
        digest = (root/('hap-'+tag)).read_text().strip()
        rev = (root/('revision-'+tag)).read_text().strip()
        if not re.fullmatch('[a-f0-9]{64}',digest) or not re.fullmatch('[a-f0-9]{40}',rev):
            raise ValueError('invalid session provenance')
        timings, sizes, failures, faults = [], [], [], []
        for phase in ['W0','S1','S2','S3','S4','S5','S6','S7']:
            batches = [r for r in data if r['label']==tag and r['phase']==phase]
            if not batches:
                continue
            calibration = []
            for b in batches:
                for v in b['samples']:
                    if v[0]=='warm' and v[3]==200:
                        calibration.extend(numeric([v[2]]))
                    if v[0]!='session':
                        continue
                    if len(v)!=14 or any(type(x) is not int or not -3<=x<=10**9 for x in v[1:]) or v[2] not in (0,1) or v[3] not in (0,1):
                        raise ValueError('invalid session measurement')
                    if v[1]<0:
                        faults.append([phase,{-1:'断开',-2:'保持断开',-3:'主动恢复'}[v[1]],
                                       v[4],v[5],v[6],v[7]+v[8]+v[9],v[13]])
                    elif v[4]!=1:
                        failures.append([phase,v[1]+1,v[2],v[3],v[4],v[5],v[6],v[13]])
            for fresh in [0,1]:
                attempts, good, missing = 0, [], 0
                totals, errors = [0,0], [0,0]
                for b in batches:
                    pairs = {}
                    for v in b['samples']:
                        if v[0]!='session' or v[1]<0 or v[3]!=fresh:
                            continue
                        attempts+=1
                        pair=pairs.setdefault(v[1],{})
                        if v[2] in pair:
                            raise ValueError('duplicate session strategy')
                        pair[v[2]]=v
                        totals[v[2]]+=1
                        errors[v[2]]+=v[4]!=1
                        missing+=v[4]!=1
                    good.extend((p[0],p[1]) for p in pairs.values() if len(p)==2 and p[0][4]==p[1][4]==1)
                if not attempts:
                    continue
                def compare(col, aggregate=median):
                    return ' / '.join(fmt(aggregate([pair[i][col] for pair in good])) for i in range(2)) if good else '—'
                diffs = [a[5]-b[5] for a,b in good]
                name = '重开' if fresh else '增量刷新'
                matrix.setdefault(phase,{})['在线'+name] = [
                    ' / '.join(map(str,totals)),
                    *[f'{fmt(median(v))} / {fmt(pct(v))}' if v else '—'
                      for v in [[pair[i][5] for pair in good] for i in (0,1)]],
                    tag+' 整页与单成员，至阅读器返回', ' / '.join(map(str,errors)),
                    '有失败或缺组' if attempts!=2*len(good) else '已采样']
                timings.append([phase,name,median(calibration) if calibration else '—',attempts,missing,len(good),
                                compare(5),compare(5,pct),median(diffs) if diffs else '—',
                                f'{min(diffs)} … {max(diffs)}' if diffs else '—'])
                sizes.append([phase,name,compare(6),compare(7),compare(8),compare(9),compare(10),compare(11,sum),compare(12,sum)])
        tables.append(block(tag+' · 独立测试会话 · '+rev[:8],
            '<p>测量包 SHA-256　<code>'+digest+'</code></p>'+
            table('网络|读取|暖校准 ms|尝试|失败|成功对|中位 ms|P95 ms|配对节省中位 ms|节省范围 ms',timings)+
            table('网络|读取|请求数|身份 B|目录 B|最近页 B|非零 TLS 次数|已知行请求合计|成员请求合计',sizes)+
            (table('网络|注入阶段|结果码|耗时 ms|请求数|接收 B|最后状态',faults) if faults else '')+
            (table('网络|对次|实验组|重开|结果码|耗时 ms|请求数|最后状态',failures) if failures else '')))
    return ('<h3>真机独立会话 · 两轮回答的重开与刷新</h3>'
            '<p>左侧为完整目录，右侧为单会话核验。lab28 在修改前强制对照两种查询。lab29 仅禁用对照组的投影，实验组由产品逻辑决定。'
            '每次从独立阅读器发起，读取身份、主机页与最近页。逐次匹配原绑定、目标、工作目录、账号、来源版本及两条最终回答。'
            '不含模型、写操作和屏幕呈现。短答不能代表长正文。正常尝试包含失败，时延只取成功配对。重开与增量刷新分开统计。</p>'
            '<p>单位为毫秒和响应正文字节。暖校准来自同批静态空页。S7 的校准在切档之前，不能当成整批 RTT。'
            '结果 1 为全部一致，0 为没有可读页，负数为拒绝、内容不符或异常。断开两次主动读取失败是预期现象。恢复项是恢复线路后主动复查，不代表自动订阅重连。</p>'+''.join(tables))


def read_pairs():
    data = rows('matepad-wifi/readpairs')
    if not data:
        return ''
    tables = []
    for label in sorted(set(r['label'] for r in data)):
        if not re.fullmatch('lab[0-9]+',label):
            raise ValueError('unknown measurement build')
        digest = (root/('hap-'+label)).read_text().strip()
        if not re.fullmatch('[a-f0-9]{64}',digest):
            raise ValueError('invalid lab fingerprint')
        records, failures = [], []
        for phase in ['W0','S1','S2','S3','S4','S5','S6','S7']:
            pairs, attempts, missed = [], 0, 0
            for run in (r for r in data if r['phase']==phase and r['label']==label):
                groups = {}
                for row in run['samples']:
                    if row[0]!='read':
                        continue
                    if len(row)!=8 or len(numeric(row[1:]))!=7 or row[2] not in (0,1) or not 0<=row[3]<=3:
                        raise ValueError('invalid read counters')
                    pair = groups.setdefault(row[1],{})
                    if row[2] in pair or row[4]<0 or row[7]<0:
                        raise ValueError('invalid read comparison')
                    pair[row[2]]=row
                    attempts += 1
                    missed += row[3]!=3
                    if row[3]!=3:
                        failures.append([phase,row[1]+1,'批次复用' if row[2] else '逐次新建',
                                         row[3],row[4],row[5],row[6],row[7]])
                pairs += [(g[0],g[1]) for g in groups.values() if len(g)==2 and g[0][3]==g[1][3]==3]
            if not attempts:
                continue
            def two(field, reduce):
                values = [[p[i][field] for p in pairs] for i in (0,1)]
                return ' / '.join(fmt(reduce(v)) if v and min(v)>=0 else '—' for v in values)
            changes = [a[4]-b[4] for a,b in pairs]
            records.append([phase,attempts,missed,len(pairs),two(4,median),two(4,pct),
                            median(changes) if changes else '—',
                            f'{min(changes)} … {max(changes)}' if changes else '—',
                            two(5,sum),two(6,sum),two(7,sum)])
        tables.append(block(label+' · 读取批次配对',
            '<p>测量包 SHA-256　<code>'+digest+'</code></p>'+
            table('档位|尝试组|失败组|成功对|中位 ms|P95 ms|配对节省中位 ms|节省范围 ms|拨号合计|非零 TLS 次数|响应 B 合计',records)+
            (table('未完成档位|组内对次|策略|已核验次数|耗时 ms|拨号|非零 TLS 次数|响应 B',failures)+
             '<p>未完成的组不计入成功时延。计数只能定位到未通过的读取次序，无法据此确定具体网络错误。</p>' if failures else '')))
    return ('<h3>单次读取的握手开销</h3><p>同包交替先后，左为逐次新建，右为只在本次读取内复用。一组为三次连续已认证身份 GET，逐次验证响应。'
            '尝试和失败按组计，时延与字节只统计成对成功的组。各档独立，少于 20 对不报 P95。'
            '拨号来自专用虚拟跳段，W0 不可观测。非零 TLS 值来自 RCP 计时。S7 每两对更换一档，不能当成固定网络。'
            '此处仅隔离生产请求实现的连接成本，未测模型、真实发送或绘制。</p>'+''.join(tables))


def device_network(builds):
    intervals, completed, requests, peaks = [], [], [], []
    for run in rows('matepad-wifi/network'):
        label, phase = run['label'], run['phase']
        if label not in builds or phase not in ('visible', 'warm-detail', 'sidebar'):
            continue
        name = label + ' · ' + {'visible':'阅读与设置','warm-detail':'两次恢复','sidebar':'侧栏'}[phase]
        rx = run['rcp_receive']
        fields = [rx[k] for k in ('seconds','received_bytes','peak_Bps','longest_at_least_1_MBps_s')]
        if len(numeric(fields)) != 4 or not 1 <= fields[0] <= 30:
            raise ValueError('invalid receive summary')
        bins = rx['windows']
        if len(bins) != fields[0] or sum(b['bytes'] for b in bins) != fields[1] or max(b['bytes'] for b in bins) != fields[2]:
            raise ValueError('inconsistent device totals')
        if sum(rx['by_route'].values()) != fields[1]:
            raise ValueError('invalid route total')
        for window in attribute_windows(run):
            if window['bytes'] != fields[2]:
                continue
            routes = window['routes']
            selected = [routes.get(k,0) for k in ('sessions','process','recent','auth','watch','updates')]
            peaks.append([name,window['bytes'],*selected,sum(routes.values())-sum(selected),
                          window['unknown'],window['classified']])
        intervals.append([name,*fields,*[rx['by_route'].get(k,0) for k in ('sessions','process','recent','overflow')]])
        records = [r for op in run['operations'].values() for r in op['requests']]
        sampled = [r for r in records if 'offset_us' in r]
        if len(records) != run['requests'] or run['ignored_lines']:
            raise ValueError('invalid request summary')
        clock = numeric([op.get('uncertainty_us') for op in run['operations'].values()])
        completed.append([name,len(records),len(sampled),sum(r['raw_bytes'] for r in sampled),
                          sum(r['encoded_bytes'] for r in sampled),run['handler_connections'],
                          run['repeated_handler_samples'],max(clock,default='—')])
        for key in ('auth','sessions','process','watch','recent','updates','other'):
            group = [r for r in records if r['route']==key]
            if group:
                sizes = [r['bytes'] for r in group]
                requests.append([name,key,len(group),sum(sizes),min(sizes),max(sizes),
                                 median(r['elapsed_ms'] for r in group),sum(r['status']!=200 for r in group)])
    if not intervals:
        return ''
    return ('<h3>短时详细诊断 · 原始 WiFi</h3>'+
            table('包与场景|整秒|接收 B|峰值 B/s|连续 ≥1 MB/s 秒|目录 B|工具 B|最近页 B|未分列 B',intervals)+
            '<p>含开关设置、侧栏和订阅流量。每秒前 8 个请求之外的字节归入未分列。表中仅摘录主要类别。不能按相同大小判定重复。'
            '计数截止 RCP 接收回调，未包含协议、HDC 或线路开销。</p>'+
            '<h3>峰值秒的响应体组成</h3>'+
            table('包与场景|峰值 B|目录|工具|最近页|身份|版本|事件|其他|仍未知|其中按时窗核对',peaks)+
            '<p>每行只看一个完整峰值秒，并列时分别列出。最后一列已计入前面各类别。'
            '请求生命周期必须全部落在观测区间内，扣除已按编号计入的字节后，仅当余量只能归入一个有溢出的秒窗才分配。'
            '跨窗无法唯一定位、已退出记录和未结束的响应保留未知。接口相同或字节相同无法证明内容重复。'
            '用户观察到的系统峰值仍未归因。</p>'+
            table('包与场景|保留请求|网关关联|原始 B|编码 B|连接|后续响应|操作校时最大半宽 μs',completed)+
            '<p>请求环形表和整秒窗口可能覆盖不同时间，不能相加。原始和编码仅统计与网关关联的响应。'
            '连接只统计 Serve 到处理器。无操作号或跨越长时间的请求不做操作校时。</p>'+
            block('按请求查看流量与耗时',table('场景|接口|次数|接收 B|最小 B|最大 B|中位 ms|非 200',requests)))


def independent_delivery():
    prefix = 'matepad-wifi/independent-'
    traces = rows(prefix+'trace')
    if not traces:
        return ''
    checked = rows(prefix+'checked')
    observed, requests = [], []
    for label, phase, clicks, cumulative in [('cand23','first','click',1), ('cand24','second','second',2)]:
        batch = [r for r in traces if r['label']==label and r['phase']==phase]
        if not batch:
            continue
        if len(batch)!=1:
            raise ValueError('duplicate device trace')
        groups = [g for g in batch[0]['operations'].values() if g['kind']=='main']
        if len(groups)!=1:
            raise ValueError('ambiguous device send')
        group = groups[0]
        relative = dict(group.get('relative_ms', []))
        reqs = group['requests']
        posts = sum(r['method']=='POST' for r in reqs)
        checks = [r for r in checked if r['label']==label and r['phase']==phase]
        verified = (len(checks)==1 and checks[0]['records']==cumulative and checks[0]['answers']==1 and
                    all(checks[0].get(k) is True for k in ('accepted','expected','scope','editor')))
        seen = [r for r in rows(prefix+clicks) if r['label']==label and r['phase']=='observed']
        names = ['feedback','saved','verified','claimed','dispatch','receipt','settled']
        def value(v):
            return v if numeric([v]) and v>=0 else '—'
        revision = (root / ('revision-' + label)).read_text().strip()
        if not re.fullmatch(r'[0-9a-f]{40}', revision):
            raise ValueError('invalid delivery build revision')
        observed.append([label,revision[:8],posts,'通过' if verified and posts==1 else '待核对',
                         *[value(relative.get(k)) for k in names],value(group.get('received_bytes')),
                         value(seen[0].get('answer')) if len(seen)==1 else '—',
                         round(group['uncertainty_us']/1000,3) if group.get('clock')=='interval' else '—'])
        for r in reqs:
            if r['route'] not in ('auth','sessions','recent','delivery') or r['method'] not in ('GET','POST'):
                raise ValueError('unknown delivery route')
            requests.append([label,r['method']+' '+r['route'],value(r['status']),value(r['bytes']),
                             value(r['elapsed_ms']),value(r.get('auth_us')),value(r.get('handler_us'))])
    fixed = rows('member-send-pairs')
    comparison = []
    for strategy, name in enumerate(['完整页','仅目标']):
        subset = [r for r in fixed if r['projection']==strategy]
        if not subset:
            continue
        if sorted(r['pair'] for r in subset)!=list(range(20)):
            raise ValueError('incomplete member comparison')
        comparison.append([name,len(subset),*[round(median(numeric([r[k] for r in subset])),3)
                                               for k in ('count','bytes','elapsed_ms')]])
    return ('<h3>独立桌面对话 · 普通包实际发送</h3>'
            '<p>原始 WiFi，详细诊断。每版仅一次。新建独立目录与空会话，按创建记录、独立路径、标题和空编辑器核对。'
            '每轮验证服务器仅新增一条已受理记录、匹配的固定输入、平板一份预期短答和空编辑器。未保存真实正文或标识。</p>'+
            table('包|提交|POST 数|结果|状态赋值|保存|会话已核验|登记|提交调用|收到回执|结算|响应合计 B|短答轮询上界|时钟半宽 ms',observed)+
            '<p>设备阶段相对点击处理起点，单位毫秒。状态赋值不代表实际呈现。短答上界从主机发起点击命令算到 HDC 读到结果，包含调试开销。'
            '时钟半宽为六次请求推断的偏差交集半宽。未观测桌面确切受理时刻、首段产生、物理帧和模型独立时间。'
            '第二轮已经存在一轮问答，目录和网络状态可能变化。不能用两次单样本推断分位数或因果提速。</p>'+
            block('发送请求与网关分段',table('包|请求|状态|响应 B|设备 ms|网关核验 μs|网关处理 μs',requests))+
            table('固定目录|配对数|行数|响应 B|本机中位 ms',comparison)+
            '<p>本机独立 HTTP 网关，固定 150 条合成会话，交替请求同一页及其中一项，逐对核实目标完全一致。'
            '保留原页偏移和唯一性，未缓存授权。不会减少服务器生成原页所需的全部工作。</p>')


def preview_pressure():
    data = rows('preview-pressure-final')
    if not data:
        return ''
    result = []
    for i, label in enumerate(['8dde4bdf · 64 MiB','5e87e45e · 128 MiB']):
        group = [r for r in data if r['variant']==i]
        if not group:
            continue
        fields = ['hit','missBytes','writeRows','writeMs','lastHits','lastMs']
        result.append([label,len(group)]+[round(median(numeric([r[k] for r in group])),3) for k in fields])
    return ('<h3>加密预览的容量与淘汰策略</h3>'
            '<p>本机内存 SQLite 使用同一组 50 张合成图和三个隔离范围，每轮写 150 份，再重建归档对象逆序校验。'
            '下表为各轮中位数。缺失字节代表需要重新获取的内容量。没有通过网络下载，未测加密开销。</p>'+
            table('提交与预算|轮次|命中份数|缺失 B|写入时查询返回行|写入 ms|最近 50 命中|最近 50 读取 ms',result)+
            '<p>反复打开的内存命中在服务端确认后更新淘汰顺序。连续十次重开相同图片至多一次写入。'
            '新版少返回目录行，减少容量淘汰，但相同 50 张的读取中位数略有增加。'
            '保留分块读取与完整校验，单块命中省去一次分配。旧版下次存图会按旧限额淘汰，无需清数据。</p>')


def device_images(matrix):
    records = rows('matepad-wifi/image-ui')
    if not records:
        return ''
    per_build, counts = [], []
    for tag in sorted({r['label'] for r in records if re.fullmatch(r'lab[0-9]{1,3}', r.get('label', ''))}, key=lambda x: int(x[3:])):
        data = [r for r in records if r.get('label') == tag]
        if not data:
            continue
        for r in data:
            if any(type(r.get(k)) is not int or not -1 <= r[k] <= 10**9 for k in
                   'status bytes ok complete_ms auth_ms receive_ms checked_ms digest_ms decode_ms'.split()):
                raise ValueError('invalid device image row')
        repeat = [r for r in data if r['phase']=='repeat' and r['ok']==1]
        latency = [r['complete_ms'] for r in repeat]
        if latency:
            per_build.append([tag, len(data), sum(r['ok'] != 1 for r in data), len(latency),
                              median(latency), pct(latency), median(r['auth_ms'] for r in repeat),
                              median(r['receive_ms']-r['auth_ms'] for r in repeat),
                              median(r['checked_ms']-r['receive_ms'] for r in repeat),
                              median(r['decode_ms']-r['digest_ms'] for r in repeat)])
        for phase, label in [('first','首次'),('repeat','连开'),('scroll','滚动返回'),('other','另一范围'),
                             ('return','切回'),('after-return','切回后再开'),('foreground','回前台'),
                             ('restart','进程重启'),('rewarm','重启后再开')]:
            group = [r for r in data if r['phase']==phase]
            if group:
                counts.append([tag,label,len(group),sum(r['status']==200 for r in group),
                               sum(r['status']==304 for r in group),sum(r['ok']!=1 for r in group),
                               sum(max(0,r['bytes']) for r in group),median([r['complete_ms'] for r in group])])
    for phase,op in [('first','首次图片加载'),('repeat','重复图片加载')]:
        batches = [[r for r in records if r['label']==label and r['phase']==phase] for label in ('lab11','lab26')]
        if not all(batches):
            continue
        times = [[r['complete_ms'] for r in group if r['ok']==1 and r['complete_ms']>=0] for group in batches]
        matrix['W0'][op] = [' / '.join(str(len(b)) for b in batches),
                            *[fmt(median(v))+' / '+fmt(pct(v)) if v else '—' for v in times],
                            'lab11 / lab26 · 同一 PNG 至加载完成',
                            ' / '.join(str(len(b)-len(v)) for b,v in zip(batches,times)),
                            '冷暖不同，不可比' if phase=='first' else '分批观察']
    sql = []
    for label, name in [('原始','before'),('首屏合并','after'),('结构查询合并前','pre17'),('结构查询合并后','post17')]:
        data = rows('preview-startup-'+name)
        if data:
            sql.append([label,len(data),median(r['initCalls'] for r in data),median(r['loadCalls'] for r in data),
                        round(median(r['totalMs'] for r in data),4)])
    return ('<h3>真机样图与启动存储</h3><p>W0，前后核验真实授权。固定 PNG 走选定 Serve，不发送凭据。'
            'lab10 为 113,297 B。lab11 起换用另一张 215,707 B 的 PNG。lab12 仅前后核验共用连接，'
            'lab13 增加加密缓存。lab26 覆盖安装后沿用已有副本，首行是安装后首次打开，未清除缓存。'
            '数字从触发到 ArkUI Image 加载完成，单位毫秒。该回调不代表物理呈现。'
            '两个范围仅模拟会话隔离，未切换真实业务会话。固定图片未包含真实聊天文件权限与目录查询。</p>'+
            table('包|总数|失败|重开成功|重开中位|重开 P95|前核验|取图|后核验|解码',per_build)+
            block('逐阶段完整下载与条件验证',table('包|操作|尝试|200|304|失败|正文 B|完成中位 ms',counts))+
            '<p>第二张样图在 lab11 和 lab12 重启后各重取 215,707 B，lab13 重启后为 304、零正文。'
            '三组重开中位依次为 195、199、203.5 毫秒，未见提速。lab13 的 P95 为 223 毫秒，超出 100 毫秒目标。'
            '50 张不同图片往返时，内存方案为 88 次完整传输、47,441,075 B，加密副本方案为 50 次、27,028,995 B。'
            '这些传输量来自合成回放。</p>'+
            '<p>内存上限 8 MiB 和 12 项。独立加密图片副本原为 64 MiB 和 256 项，5e87e45e 起为 128 MiB 和 512 项。损坏或被淘汰的副本只能在线重取。'
            '桌面图片替换回归检查摘要和响应体使用同一快照。设备静态图片不经过该分支。</p>'+
            preview_pressure()+table('已有库|样本|初始化调用|首屏查询|本机总中位 ms',sql)+
            '<p>SQLite 重新打开合成数据库，非加密，操作系统文件缓存可能已暖。只检验调用数和内容。'
            '删除缓存、升级中断、旧版回读、撤权和保留草稿均用独立副本验证。</p>')


def device_node():
    data = rows('matepad-wifi/node-ui')
    if not data:
        return ''
    summary, policies = [], []
    versions = {'lab24':'全程', 'lab25':'仅拨号'}
    for run in data:
        label = run['label']
        if label not in versions:
            raise ValueError('unknown node experiment')
        revision = (root/('revision-'+label)).read_text().strip()
        digest = (root/('hap-'+label)).read_text().strip()
        if not re.fullmatch(r'[a-f0-9]{40}',revision) or not re.fullmatch(r'[a-f0-9]{64}',digest):
            raise ValueError('missing node provenance')
        if not run['clean'] or len(run['rows'])!=20:
            summary.append([label,revision[:8],'中止',len(run['rows'])]+['—']*10)
            continue
        for i,r in enumerate(run['rows']):
            if (len(r)!=12 or any(type(v)!=int or v<0 or v>60000 for v in r) or
                    r[0]!=i or r[1]!=[350,50,50,350][i%4] or r[2]!=1 or
                    r[4:10]!=sorted(r[4:10]) or r[10]<1 or r[11]<1):
                raise ValueError('invalid node timing')
        for delay in (350,50):
            group = [r for r in run['rows'] if r[1]==delay]
            measures = [[r[4],r[5]-r[4],r[6]-r[5],r[7]-r[6],r[9]-r[8],r[11],r[3]] for r in group]
            lags = [m[4] for m in measures]
            summary.append([label,revision[:8],versions[label]+' '+str(delay),len(group)]+
                           [median(v) for v in zip(*measures)]+[min(lags),max(lags),sum(r[10]-1 for r in group)])
    replay = rows('node-actual')
    if replay:
        if Counter((r['label'],r['i'],r['variant']) for r in replay)!=Counter(
                (run['label'],i,v) for run in data if run['clean'] for i in range(20) for v in range(2)):
            raise ValueError('unpaired node replay')
        for variant,name in enumerate(('固定 350','拨号 50')):
            group = [r for r in replay if r['variant']==variant]
            for key in ('lag','polls'):
                if any(type(r[key])!=int or not 0<=r[key]<=1000 for r in group):
                    raise ValueError('invalid node replay')
            policies.append([name,len(group)]+[measure([r[k] for r in group])
                             for k in ('lag','polls') for measure in (median,pct,max)])
    return ('<h3>真机 WiFi · 进程内重新建立节点</h3>'+
            table('包|源码|查询间隔 ms|n|读存储|Start|等 Running|解析与 TCP|发布到发现|查询次数|到代理就绪|发现最小|发现最大|额外拨号总数',summary)+
            '<p>各阶段以毫秒中位数列出，每组十次，发现最小及最大指发布到发现的范围。每四次按 350、50、50、350 毫秒交错。'
            '首次探测仅连接已选电脑的 443，不读取业务。每次关闭节点，数据取自 node-ui.jsonl。'
            'Go 端从代理就绪到 ArkTS 读到状态是可直接测得的发现延迟。'
            '节点启动和首次 TCP 探测存在秒级波动。不能将总时长差全部归因于查询间隔。lab25 较短间隔组从启动到代理就绪用时更长，未证明端到端加速。未确认每次请求的实际直连或中继路径。</p>'+
            (block('固定已测节点时间线 · ArkTS 回放',table('策略|n|发现中位 ms|P95|最大|查询中位|P95|最大',policies)+
                   '<p>对每次实际节点进入 Running 与代理发布的时间点，分别运行两版打开逻辑，比较发现延迟与本机查询次数。'
                   '回放使用确定性计时器，未模拟线程调度和应用冷启动，不能合并到真机样本。</p>') if policies else ''))


def device_path():
    stats = []
    for source, name in [('peer-validation', '隔离测量期间'), ('peer-path', '普通包 WiFi'),
                         ('peer-lab34', '发送前核验期间'), ('peer-cand28','末轮矩阵与普通包观察期间')]:
        data = rows('matepad-wifi/'+source)
        if not data:
            continue
        if any(r.get('path') not in ('unknown','direct','peerRelay','relayIndicated')
               or any(r.get(k) is not None and (type(r[k]) is not int or r[k]<0) for k in ('rx','tx'))
               or type(r.get('elapsedMs')) is not int or r['elapsedMs']<0 for r in data):
            raise ValueError('invalid peer counters')
        active = [r for r in data if (r.get('rx') or 0)+(r.get('tx') or 0)>0]
        stats.append([name, len(data), len(active), sum(r['path']=='direct' for r in active),
                      sum(r['path']=='peerRelay' for r in active),sum(r['path']=='relayIndicated' for r in active),
                      sum(r['path']=='unknown' for r in data),sum(r.get('rx') or 0 for r in active),
                      sum(r.get('tx') or 0 for r in active),max((round((r.get('tx') or 0)*1000/r['elapsedMs'])
                          for r in active if r['elapsedMs']>=800),default='—')])
    if not stats:
        return ''
    return ('<h3>Linux 活跃对端路径</h3>'+
            table('窗口|间隔|有流量|活跃直连|节点中继|中继指示|未知间隔|收 B|发 B|峰值发 B/s',stats)+
            '<p>仅观察系统 Tailscale 每秒状态，唯一在线活跃对端匹配鸿蒙节点。相邻快照的地址状态均支持直连，'
            '才将有流量的区间计入活跃直连。中继指示不能证明实际业务经过 DERP。'
            '计数是节点总量，不能与 RCP 相加，亦不能区分单个请求或排除秒内切换。'
            '独立实验分别覆盖 lab17 与 lab34 的部分时段。普通包采样独立。峰值只计有效间隔至少 800 ms 的区间。</p>')


def device_startup():
    records = rows('matepad-wifi/startup-ui')
    if not records:
        return ''
    groups = {}
    seen = set()
    for r in records:
        label = r['label']
        if not re.fullmatch(r'lab[0-9]{1,3}', label) or any(
                type(r[k]) is not int or not -1 <= r[k] <= 10**7
                for k in 'n units save init load exact tail frame'.split()):
            raise ValueError('invalid startup record')
        if (label, r['n']) in seen or r['exact'] not in (0, 1):
            raise ValueError('ambiguous startup record')
        seen.add((label, r['n']))
        groups.setdefault((label, r['units']), []).append(r)
    results = []
    for (label, size), data in groups.items():
        values = [[r[k] for r in data if r[k] >= 0] for k in ('save','init','load','tail','frame')]
        results.append([label, size, len(data), sum(r['exact'] for r in data), len(values[-1]),
                        *[median(v) if v else '—' for v in values], max(values[-1],default='—')])
    return ('<h3>真机加密库重开与长回答排版</h3>'+
            table('包|正文单元|次数|原文相同|帧回调|保存|重开初始化|读取|读完至末段|重开至帧|最慢至帧',results)+
            '<p>同进程独立加密库，打开前关闭句柄。正文按 UTF-16 计数。时间为毫秒，中位数，末列为最大值。'
            '每组十次不报 P95。最后两段时间只统计取得回调的样本。lab15、lab16、lab18 使用同一测试页、文本和固定顺序。lab16 按块分组，lab18 又合并了结构查询。'
            '两个长样本各含 960 个重复段落。首轮 lab14 的 1,060 段样本超出 1,024 块保护条件，'
            '尾标并入纯文本，独立末段探针超时。不能据此判断正文缺失。</p>'
            '<p>旧上限拒绝完整长答复。扩容后按整条消息淘汰，先移除最早一条。列表分组保留完整 Markdown 块，'
            '减少一次创建的控件数。帧为空闲回调，不能代表物理呈现。合成绑定、无网络，非冷进程。'
            '设备阶段见 startup-ui.jsonl。加密库重开成本仍高，需结合普通包冷启动另验。</p>')


def device_preflight(matrix):
    runs = rows('matepad-wifi/preflight')
    if not runs:
        return ''
    tables = []
    for tag in sorted({g['label'] for g in runs}):
        if not re.fullmatch('lab[0-9]+',tag):
            raise ValueError('invalid preflight build')
        digest = (root/('hap-'+tag)).read_text().strip()
        rev = (root/('revision-'+tag)).read_text().strip()
        if not re.fullmatch('[0-9a-f]{40}',rev) or not re.fullmatch('[0-9a-f]{64}',digest):
            raise ValueError('invalid preflight provenance')
        summary, durations = [], []
        for index in range(8):
            phase = 'S'+str(index) if index else 'W0'
            groups = [g for g in runs if g['label']==tag and g['phase']==phase]
            if not groups:
                continue
            warm, pairs = [], []
            failed = [0,0]
            planned = (10,10,10,10,10,5,4,5)[index]*len(groups)
            for group in groups:
                warm.extend(r[2] for r in group['samples'] if r[0]=='warm' and r[3]==200)
                checks = [r for r in group['samples'] if r[0]=='check']
                for j,r in enumerate(checks):
                    if (len(r)!=15 or any(type(n) is not int for n in r[1:]) or
                            r[1]!=j//2 or r[2]!=(j//2+j%2)%2 or r[3] not in (-1,0,1)):
                        raise ValueError('invalid preflight row')
                    if r[3]!=1:
                        failed[r[2]] += 1
                    elif (r[7:9]!=[4,1] or r[14]!=1 or min(r[10:14])<=0 or not 0<=r[5]<=r[6]<=r[4]):
                        raise ValueError('invalid five-GET proof')
                    if j%2 and checks[j-1][3]==r[3]==1:
                        pairs.append(sorted(checks[j-1:j+1],key=lambda a:a[2]))
            if len(pairs)>planned:
                raise ValueError('unexpected preflight sample count')
            times = [[p[i][4] for p in pairs] for i in (0,1)]
            def mid(values):
                return median(values) if values else '—'
            def both(fn):
                return ' / '.join(fmt(mid([fn(p[i]) for p in pairs])) for i in (0,1))
            missing = planned-len(pairs)
            summary.append([phase,len(pairs),*failed,missing,mid(warm),both(lambda r:r[4]),
                            mid([a[4]-b[4] for a,b in pairs]),pct(times[0]),pct(times[1]),
                            both(lambda r:r[9]),both(lambda r:sum(r[10:14]))])
            durations.append([phase,both(lambda r:r[5]),both(lambda r:r[6]-r[5]),both(lambda r:r[4]-r[6])])
            matrix.setdefault(phase,{})['发送前只读核验'] = [str(len(pairs))+' 对',
                *[fmt(mid(t))+' / '+fmt(pct(t)) for t in times],tag+' · 五次 GET',
                ' / '.join(map(str,failed)),'缺 '+str(missing)+' 对' if missing else '已配对']
        stops = sum(r.get('label')==tag and r.get('reason')=='runner-stopped-before-tap'
                    for r in rows('matepad-wifi/probe-errors'))
        tables.append(block(tag+' · 发送前五次只读核验',
            '<p>提交 '+rev[:8]+' · 测量包 <code>'+digest+'</code>。同包交替对照，左为三组连接，右为一次核验内复用。'
            '普通包诊断关闭，测量包仅对实验请求采集 RCP 时间。W0 多批合并。校准列为单个预热请求中位毫秒。'
            '启动下一档前采集器中断 '+str(stops)+' 次，保留此前样本，未发起的请求不计入失败。</p>'+
            table('档位|成功对|左失败|右失败|缺对|校准|总耗时中位 ms|节省中位 ms|左 P95|右 P95|非零 TLS 中位|响应 B 中位',summary)+
            table('档位|身份、目录与最近页 ms|投递状态 ms|末次身份与释放 ms',durations)+
            '<p>阶段分别取中位，不能直接求和。只使用从未提交的随机编号查询状态，固定对话的两份终稿、账号、来源版本、工作目录和权限均须匹配。'
            '计时不含编辑器、草稿登记、POST、模型或绘制。配对节省为每对相减后取中位，失败和已启动批次中的缺对单列。</p>'))
    return '<h3>真机主聊 · 发送前只读核验</h3>'+''.join(tables)


def device_lab():
    data = rows('matepad-wifi/skill-matrix')
    if not data:
        return ''
    summary, versions = [], []
    for series, run in enumerate(data,1):
        gateway, normal, measured = run['gateway'], run['normal'], run['measured']
        if not re.fullmatch('[0-9a-f]{8}', gateway) or not all(
                re.fullmatch('[0-9a-f]{64}', d) for d in (normal, measured)):
            raise ValueError('invalid matrix build')
        versions.append([series,gateway,normal,measured,'已核实' if run['verified'] is True else '未核实'])
        for index in range(8):
            pairs, failures, pending = [], 0, 0
            for batch in run['records']:
                if batch['index'] != index:
                    continue
                samples = [r for r in batch['samples'] if r[0]=='read']
                pending += (10,10,10,10,10,10,5,6)[index]
                failures += sum(r[3]!=3 for r in samples)
                for i in range(1,len(samples),2):
                    a,b = sorted(samples[i-1:i+1],key=lambda r:r[2])
                    if a[1]!=b[1] or a[2]!=0 or b[2]!=1:
                        raise ValueError('invalid matrix read pair')
                    if a[3]==b[3]==3:
                        pairs.append((a[4],b[4]))
            left = numeric([a for a,b in pairs])
            right = numeric([b for a,b in pairs])
            if len(left)!=len(pairs) or len(right)!=len(pairs) or pending<len(pairs):
                raise ValueError('invalid matrix timing')
            summary.append([series,gateway,'S'+str(index) if index else 'W0',len(pairs),failures,pending-len(pairs),
                            median(left) if left else '—',median(right) if right else '—',
                            median(a-b for a,b in pairs) if pairs else '—',pct(left),pct(right)])
    return ('<h3>鸿蒙性能回归 · 八档连续读取</h3>'+
            table('轮次|网关|普通包 SHA-256|测量包 SHA-256|安装恢复及原测试终稿',versions)+
            table('轮次|网关|档位|成功对|失败组|缺对|新建中位|复用中位|配对节省中位|新建 P95|复用 P95',summary)+
            '<p>同一测量包内交替执行三次身份读取，单位毫秒。先后夹测 W0，S1 至 S7 为专用连接模拟。'
            '两次 W0 合并显示。工具不测发送、业务正文、绘制或实际中继。不能将同包策略差异解释为版本收益。</p>')


def rollout_reads():
    summary = []
    for phase, label in [('before','原实现'),('after','分块合并')]:
        data = rows('member-rollout-'+phase)
        if not data:
            continue
        for size in [32,1024,4096,8192]:
            for route, title in [('input','输入时间'),('recent','最近一轮')]:
                batch = [r for r in data if r['kib']==size and r['operation']==route]
                if sorted(r['iteration'] for r in batch)!=list(range(20)):
                    raise ValueError('incomplete history scan')
                times = numeric([r['elapsed_us'] for r in batch])
                summary.append([label,title,size,len(times),min(times),median(times),pct(times),max(times)])
    if not summary:
        return ''
    return block('大行历史的反向读取 · 本机合成',
                 '<p>单位微秒。每次清空输入时间对象缓存，保留系统页缓存，交替执行两个读取入口。'
                 '核对完整字节、轮次和时间。未计入应用绘制或传输。</p>'+
                 table('方式|读取|单行负载 KiB|样本|最小|中位|P95|最大',summary))


def gateway_checks():
    labels = [('member-directory','成员核对','gateway-directory'),('member-linear','长行合并','gateway-linear')]
    checks = ['backend','desktop','harmony','go','boundaries','notes','paired']
    summary = []
    for prefix, name, mark in labels:
        file = root/(prefix+'-revision')
        if not file.exists():
            continue
        commit = file.read_text().strip()
        if not re.fullmatch('[0-9a-f]{40}',commit):
            raise ValueError('invalid gateway revision')
        proof = root/'matepad-wifi'/(mark+'.json')
        verified = proof.is_file() and json.loads(proof.read_text()) == dict(
            owned=True, serve443=True, funnel=False, tasksEmpty=True, instanceChanged=True, healthy=True, sameSocket=True)
        statuses = []
        for key in checks:
            path = root/(prefix+'-'+key)
            rc = path.with_suffix('.rc')
            statuses.append('未测' if not path.exists() or not path.stat().st_size or not rc.is_file() else
                            '通过' if rc.read_text().strip()=='0' else '失败')
        summary.append([name,commit[:8],*statuses,'通过' if verified else '未核实'])
    return (table('网关改动|提交|后端|桌面|鸿蒙|Go 竞态|边界|笔记|合成 HTTP|重启与任务核验',summary)
            if summary else '')


def directory_lookup():
    results, observations, streams = [], [], []
    trials = rows('matepad-wifi/directory-trace')
    for phase, name in [('before','A · 原网关'), ('after','A · 成员核对'),
                        ('previous','B · 成员核对'), ('linear','B · 长行合并')]:
        data = rows('member-directory-'+phase)
        for projection, title in [(1,'成员'), (0,'整页')]:
            for change in [True,False]:
                group = [r for r in data if r['projection']==projection and r['changed'] is change]
                if not group:
                    continue
                if sorted(r['pair'] for r in group)!=list(range(20)):
                    raise ValueError('incomplete directory workload')
                ms = [v/1000 for v in numeric([r['elapsed_us'] for r in group])]
                results.append([name,title,'追加' if change else '预热',len(group),
                                *[median(numeric([r[k] for r in group])) for k in ('visits','size','scan_us')],
                                median(ms),pct(ms)])
        label = 'cand26' if phase in ('before','after') else 'hpl'
        selected = [t for t in trials if t['phase']==phase]
        if any(t['label'] != label for t in selected):
            raise ValueError('unexpected device build')
        operations = [op for t in selected for op in t['operations'].values()]
        records = [r for op in operations for r in op['requests']]
        if any(r['route']=='sessions' and r['bytes'] not in (1349,36303) for r in records):
            raise ValueError('unclassified directory response')
        if selected:
            timings = [dict(op.get('relative_ms', [])) for op in operations if op['kind']=='stream']
            first = numeric([t.get('firstBytes') for t in timings])
            streams.append([name,len(selected),len(timings),len(first),median(first) if first else '—',
                            min(first,default='—'),max(first,default='—')])
        for route, size, title in [('sessions',1349,'成员'), ('sessions',36303,'整页'), ('auth',None,'身份'),
                                   ('recent',None,'最近页')]:
            match = [r for r in records if r['route']==route and (size is None or r['bytes']==size)]
            group = [r for r in match if r['status']==200 and 'handler_us' in r and 'auth_us' in r]
            if not group:
                continue
            handlers = numeric([r['handler_us'] for r in group])
            elapsed = numeric([r['elapsed_ms'] for r in group])
            observations.append([name,title,len(match),len(match)-len(group),
                                 median(numeric([r['auth_us'] for r in group])),median(handlers),
                                 pct(handlers),max(handlers),median(elapsed),pct(elapsed),
                                 sum(1 for r in group if r.get('rcp_ms',[0]*5)[2]>0)])
    if not results and not observations:
        return ''
    return ('<h3>Linux 目录核对 · 无关历史扫描</h3>'
            '<p>合成目录 150 行，按同一主机页返回 101 行或其中一项。只向无关的约 6 MiB 历史追加。'
            '预热组在两次请求前先单独读完整页。每组 20 对，逐次核对返回内容一致。读取次数含元数据缓存命中。</p>'+
            table('版本|范围|无关历史|次数|时间读取次数|响应 B|读取合计 μs 中位|HTTP 中位 ms|P95 ms',results)+
            '<p>原始 WiFi，独立两轮对话。A 为 cand26，B 为 Skill 恢复的同源码普通包。各自组内同一包。按响应大小识别固定成员与整页，耗时仅统计带网关计时的成功请求。'
            '每组连续三次切回前台，非零 TLS 取自 RCP。请求存在重叠，未逐次配对，不能把网关处理差值当成整次恢复收益。</p>'+
            table('版本|接口|请求|失败或缺计时|网关核验中位 μs|处理中位 μs|处理 P95 μs|处理最大 μs|设备中位 ms|设备 P95 ms|非零 TLS',observations)+
            table('版本|批次|订阅|有首字节|首字节中位 ms|最小|最大',streams))


def window_comparison():
    samples = rows('matepad-wifi/window-path')
    if not samples:
        return ''
    launches = rows('matepad-wifi/launch')
    groups, overview = [], []
    for label, name, adopted in [('lab32','常规打开',0),('lab33','窗口预开',1)]:
        batch = [r for r in samples if r['label']==label]
        digest = (root/('hap-'+label)).read_text().strip()
        if not re.fullmatch('[a-f0-9]{64}', digest):
            raise ValueError('invalid window provenance')
        stages = {r['iteration']:r['stages'] for r in batch if r['changed'] is True and
                  r['stages'].get('预开接收')==adopted and type(r['iteration']) is int}
        if len(stages) != len(batch):
            raise ValueError('invalid or duplicate window sample')
        groups.append(stages)
        values = numeric([v.get('窗口至正文') for v in stages.values()])
        if not values or len(values)!=len(batch):
            raise ValueError('missing window timing')
        delayed = sum(r.get('idle') is False for r in launches if r['label']==label)
        overview.append([label,name,len(values),delayed,*[median(numeric([s[k] for s in stages.values()]))
                         for k in ('窗口至页面','候选正文可见','窗口至正文')],min(values),max(values),digest[:12]])
    a,b = groups
    if a.keys()!=b.keys():
        raise ValueError('unmatched window trials')
    delta = [a[i]['窗口至正文']-b[i]['窗口至正文'] for i in sorted(a)]
    return ('<h3>窗口创建到缓存正文可见 · 交替冷启动</h3>'+
            table('包|打开方式|进程变化|编辑器首轮超时|窗口至页面|页面至文字|窗口至文字|最小|最大|包摘要前缀',overview)+
            f'<p>毫秒，各列分别取中位。逐对节省中位 {fmt(median(delta))}，范围 {min(delta)} 至 {max(delta)}，'
            f'共 {sum(x>0 for x in delta)} 对更快，{sum(x<0 for x in delta)} 对更慢。首轮未见编辑器的样本保留，延长观察后均恢复。'
            '文字可见区回调不等于物理帧。窗口之前的进程创建不计入。两份短答，W0。未采用跨窗口预开数据库。</p>')


def device_cold_path():
    data = rows('matepad-wifi/cold-path')
    result = []
    for label in sorted({r['label'] for r in data}):
        if not re.fullmatch('lab[0-9]+', label):
            raise ValueError('invalid cold path build')
        rev = (root/('revision-'+label)).read_text().strip()
        digest = (root/('hap-'+label)).read_text().strip()
        if not re.fullmatch('[a-f0-9]{40}', rev) or not re.fullmatch('[a-f0-9]{64}', digest):
            raise ValueError('invalid cold path provenance')
        batch = [r for r in data if r['label']==label]
        stages = [r['stages'] for r in batch if r['changed'] is True]
        table_rows = []
        for start,end in [('冷启动','库已打开'),('库已打开','归档就绪'),('冷启动','归档就绪'),
                          ('取绑定开始','取绑定结束'),('等待绑定结束','凭据核对结束'),
                          ('启动查询开始','启动查询结束'),('启动查询结束','建立页面结束'),
                          ('候选回调结束','候选正文可见'),('冷启动','候选正文可见'),('冷启动','原生身份核验')]:
            elapsed = [s[end]-s[start] for s in stages if type(s.get(start)) is int and type(s.get(end)) is int
                       and 0<=s[start]<=s[end]]
            table_rows.append([start,end,len(batch),len(elapsed),len(batch)-len(elapsed),
                               min(elapsed,default='—'),median(elapsed) if elapsed else '—',pct(elapsed),max(elapsed,default='—')])
        result.append(block(label+' · 冷进程本机正文分段 · '+rev[:8],
            '<p>测量包 SHA-256　<code>'+digest+'</code></p>'
            '<p>独立两轮短答，W0，同签名保留数据覆盖安装。每次核对进程变化和终稿。计时起点为页面初始化，'
            '不含进程创建。绑定读取与加密库初始化并行，不可相加。查询时间包含 RDB 返回与取值。'
            '可见指文字行进入可见区域，未观测物理帧。后续身份核验另计，不能把本机文字视为已联网。</p>'+
            table('起点|终点|尝试|有效|未取得|最小 ms|中位 ms|P95 ms|最大 ms',table_rows)))
    return ''.join(result)


def startup_timeout():
    data = rows('matepad-wifi/timeout-cold')
    if not data:
        return ''
    tag = 'lab35'
    digest = (root/('hap-'+tag)).read_text().strip()
    revision = (root/('revision-'+tag)).read_text().strip()
    if not re.fullmatch('[a-f0-9]{64}',digest) or not re.fullmatch('[a-f0-9]{40}',revision):
        raise ValueError('invalid timeout trial build')
    summary = []
    for i,r in enumerate(data):
        if r['label']!=tag or type(r['iteration']) is not int or r['iteration']!=i:
            raise ValueError('invalid timeout trial')
        times = [r.get(k) for k in ('节点启动','候选正文可见','节点启动超时','节点重新建立','发现节点就绪','原生身份核验')]
        ok = (cold_verified(r) and all(type(t) is int and t>=0 for t in times) and
              times[1]<times[2]<=times[3]<times[4]<times[5] and times[0]<times[2])
        summary.append([i+1,'通过' if ok else '未核实',*[t if type(t) is int else '—' for t in times],
                        times[-1]-times[3] if ok else '—'])
    return ('<h3>真机静默启动超时注入 · '+tag+' · '+revision[:8]+'</h3>'+
            '<p>测量包 SHA-256　<code>'+digest+'</code>。首个节点启动替换为四轮等待和一次超时。'
            '随后使用真实私网、原绑定和两轮固定短答。仅验证恢复路径，不模拟 30 秒实际等待，无法推定自然失败原因。</p>'+
            table('轮次|核对|开始 ms|本机正文|注入超时|重建|节点就绪|身份|重建至身份',summary))


def cold_verified(row):
    return all(row.get(k) is True for k in ('changed','confirmed','disabled'))


def final_cold(tag):
    data = [r for r in rows('matepad-wifi/final-cold') if r['label']==tag]
    if not data:
        return ''
    if any(type(r['iteration']) is not int or r['iteration'] != i for i,r in enumerate(data)):
        raise ValueError('duplicate or missing cold trial')
    good = [r for r in data if cold_verified(r)]
    offline = {r['iteration'] for r in data if r.get('offline') is True}
    retries = [r for r in rows('matepad-wifi/retry-cold') if r['label']==tag]
    recovered = set()
    for r in retries:
        i = r['iteration']
        if (type(i) is not int or i not in offline or i in recovered or
                type(r['upper_ms']) is not int or r['upper_ms']<0 or type(r['recovered']) is not bool):
            raise ValueError('invalid retry observation')
        if r['recovered']:
            recovered.add(i)
    summary = []
    local = ['归档就绪','本机候选就绪','候选正文可见']
    for key in local+['尝试连接电脑','发现节点就绪','原生身份核验','目录数据就绪','在线页已核对']:
        times = [r[key] for r in good if (key in local or r['iteration'] not in offline)
                 and type(r.get(key)) is int and r[key]>=0]
        summary.append([key,len(times),len(data)-len(times),min(times,default='—'),
                        median(times) if times else '—',pct(times),max(times,default='—')])
    segments = []
    for first,last in [('归档就绪','本机候选就绪'),('本机候选就绪','候选正文可见'),('发现节点就绪','原生身份核验')]:
        values = [r[last]-r[first] for r in good if type(r.get(first)) is int and type(r.get(last)) is int
                  and 0<=r[first]<=r[last] and (last!='原生身份核验' or r['iteration'] not in offline)]
        if values:
            segments.append([first+' → '+last,len(values),min(values),median(values),pct(values),max(values)])
    visible = [r['候选正文可见'] for r in good if type(r.get('候选正文可见')) is int and r['候选正文可见']>=0]
    target = ''
    if len(visible)>=20:
        status = '达到' if pct(visible)<200 else '未达到'
        target = ('<p>本机正文可见 P95 '+fmt(pct(visible))+' 毫秒，'+status+' 200 毫秒以内的目标。'
                  '共 '+str(sum(t>=200 for t in visible))+' 次达到或超过 200 毫秒。单个阶段分位数不能相加。</p>')
    launches = [r for r in rows('matepad-wifi/launch') if r['label']==tag]
    readonly = sum(r.get('readonly') is True for r in good)
    observed_readonly = sum(r.get('readonly') is True for r in launches)
    late = numeric([r['observed_ms'] for r in launches if r['idle'] is False and r.get('readonly') is not True])
    recovery = [[i+1,'是' if data[i].get('changed') is True else '未核实',
                 data[i]['候选正文可见'] if type(data[i].get('候选正文可见')) is int else '—',
                 '已恢复' if i in recovered else '未确认',
                 ' / '.join(fmt(r['upper_ms']) for r in retries if r['iteration']==i) or '—']
                for i in sorted(offline)]
    return ('<h3>普通包固定两轮短答 · '+escape(tag)+'</h3>'+
            '<p>独立冷启动组共 '+str(len(data))+' 次，其中 '+str(len(good))+' 次确认进程更换、两轮问答匹配、无待处理输入和诊断关闭。'
            '其中核对时在线只读 '+str(readonly)+' 次。上游未打开时保持只读，不能按编辑器就绪统计。'
            '逐次保数据覆盖后从原生页面初始化计时，正文取首个有文字的消息行进入可见区，未包含进程创建、桌面点击或物理显示。'
            '目录与在线页从各自请求起点计时。与逐次列表有重叠，不相加。</p>'+
            table('阶段|有记录|未核实或缺失|最小 ms|中位 ms|P95 ms|最大 ms',summary)+
            target+table('同次阶段差|有效 n|最小 ms|中位 ms|P95 ms|最大 ms',segments)+
            '<p>首次停在离线页 '+str(len(offline))+' 次。手动重新连接后确认恢复 '+str(len(recovered))+
            ' 次。重试不计入首次联网分布，未核实进程更换的记录仅单列。</p>'+
            (table('第几次|进程变化已核实|本机正文 ms|手动重连|编辑器轮询上界 ms',recovery) if recovery else '')+
            '<p>该版本另按无线调试轮询编辑器，含其他实验恢复普通包时的启动。共 '+str(len(launches))+
            ' 次启动，首轮单独识别在线只读 '+str(observed_readonly)+' 次，未见编辑器且未分类 '+str(len(late))+
            ' 次，最长未分类时长 '+fmt(max(late,default='—'))+
            ' ms。首次采集器只认编辑器，后来才识别的只读状态未改写原始轮询。编辑器可见不能证明已受理。</p>')


def device_resources(tag):
    samples = [r for r in rows('matepad-wifi/resources') if r['label']==tag]
    observations = [r for r in rows('matepad-wifi/read-resume') if r['label']==tag]
    if not samples:
        return ''
    batches = []
    counters = [r for r in rows('matepad-wifi/smartperf') if r['label']==tag]
    for i,r in enumerate(samples):
        if r['iteration']!=i or r.get('same') is not True or type(r.get('elapsed_ms')) is not int:
            raise ValueError('invalid device resource window')
        records = [g for g in counters if g['phase']=='resume-'+str(i)]
        if len(records)>1:
            raise ValueError('duplicate SmartPerf batch')
        readings = records[0]['samples'] if records else []
        values = []
        for key in ['pss','ProcCpuUsage','soc_thermal']:
            group = numeric([v.get(key) for v in readings])
            values.append(round(median(group),2) if group else '—')
        batches.append([i,r['elapsed_ms']/1000,len(readings),*values,
                        *[r[k] if type(r.get(k)) is int and r[k]>=0 else '—' for k in ('Threads','fds','VmRSS')]])
    def observed(readonly):
        return [r['ticks'][-1][0] for r in observations if r['same'] is True and r.get('readonly') is readonly
                and r['ticks'][-1][2] is True and type(r['ticks'][-1][0]) is int]
    verified, editors = observed(True), observed(False)
    elapsed = []
    reused = 0
    for r in rows('matepad-wifi/stages'):
        if r['label']!=tag or r['phase']!='resource-warm':
            continue
        # The view retains earlier attempts. Only take this batch's four
        # latest starts, evicting whole incomplete records before aggregation.
        attempts = [item for item in r['stages'] if item.get('回前台')==0][-4:]
        reused += sum('节点已复用' in item for item in attempts)
        elapsed.extend(item['恢复核验通过'] for item in attempts if type(item.get('恢复核验通过')) is int)
    def timing(data):
        return [len(data),min(data,default='—'),median(data) if data else '—',pct(data),max(data,default='—')]
    keyboard = [r for r in rows('matepad-wifi/keyboard') if r['label']==tag]
    clear = [r for r in keyboard if r.get('raised') is True and r.get('checked') is True and
             type(r.get('shift')) is int and r['shift']>0 and type(r.get('drift')) is int and 0<=r['drift']<=2]
    ime = ''
    if keyboard:
        ime = ('<p>竖屏空编辑器键盘开合 '+str(len(keyboard))+' 次，原目标、空输入、两份短答和位置复核通过 '+
               str(len(clear))+' 次。最大位置偏差 '+fmt(max((r['drift'] for r in clear),default='—'))+
               ' 像素。未输入文字，未测输入法候选、物理按键或横屏。</p>')
    return ('<h3>普通包 · 同进程恢复与资源观察</h3>'+
            '<p>前后台切换 '+str(len(observations))+' 次，按原有两条短答与空输入或只读入口核对。未主动打开桌面对话。'
            '同进程且得到相应控件 '+str(len(verified)+len(editors))+' 次。'
            '节点复用标记 '+str(reused)+' 次。页面可先于身份恢复显示，不能由此判断可写。核验阶段可能因记录窗口不足而缺失。</p>'+ime+
            table('观察点|有效 n|最小 ms|中位 ms|P95 ms|最大 ms',
                  [['无线轮询只读入口',*timing(verified)],['无线轮询空编辑器',*timing(editors)],
                   ['恢复核验通过',*timing(elapsed)]])+
            table('批次|相对秒|样本|PSS KiB|进程 CPU %|SoC °C|线程|描述符|RSS KiB',batches)+
            '<p>SmartPerf 每批取中位，线程、描述符、RSS 仅在系统允许时读取进程计数。缺项不作零。'
            '批次 0 为初始状态，1–5 每批四次回前台、两次开关侧栏，6 为另静置一分钟。数据与下方分批表重叠。'
            'PSS 和线程静置后仍高于起点，需更长观察。键盘后另采一批，未再核实与前述窗口同一进程。</p>')


def device_results(tag):
    """Summarize only recognized builds and numeric observations from the device."""
    base = 'matepad-wifi/'
    installs = rows(base+'installation')
    stages = rows(base+'stages')
    resumes = rows(base+'resume')
    slides = rows(base+'sidebar')
    resumes.extend(r for r in rows(base+'read-resume') if r.get('readonly') is False)
    sp = rows(base+'smartperf')
    if not installs:
        return '<p>未提供设备安装证据。</p>', {}
    builds = list(dict.fromkeys(['base', 'cand10', 'cand11', 'cand12', 'cand13', 'cand14', 'cand15', 'cand16', 'cand17', 'cand18', 'cand20', 'cand21', 'cand22', 'cand23', 'cand24', 'cand25', 'cand26', 'cand27', tag]))
    startup, wake, health, matrix = [], [], [], {}
    def samples(data, label):
        return [r for r in data if r.get('label') == label]
    def summary(v):
        return f'{fmt(median(v))} / {fmt(pct(v))}' if v else '—'
    def cold_samples(label):
        fixed = samples(rows(base+'final-cold'),label)
        if fixed:
            return [(r.get('候选正文可见'),type(r.get('候选正文可见')) is int and
                     r['候选正文可见']>=0 and cold_verified(r)) for r in fixed]
        timed = []
        for r in samples(stages, label):
            if r['phase'] != 'cold':
                continue
            visible = numeric([stage.get('候选正文可见') for stage in r['stages']])
            if visible:
                timed.append((visible[0], True))
        return timed
    for label in builds:
        installed = samples(installs,label)
        if not installed:
            continue
        ok = all(all(i.get(key) is True for key in ('signature','retained','success')) for i in installed)
        cold = [r['stages'] for r in samples(stages,label) if r['phase']=='cold']
        for i, group in enumerate(cold or [[]], 1):
            values = [next(iter(numeric([r.get(k) for r in group])), '—') for k in
                      ('归档就绪','本机候选就绪','候选正文可见','发现节点就绪','原生身份核验','目录数据就绪','在线页已核对')]
            startup.append([label+' · '+str(i),'通过' if ok else '失败',*values])
        runs = samples(resumes,label)
        times = numeric([r['ticks'][-1][0] for r in runs if r['ticks'][-1][2] is True])
        failed = numeric([r['ticks'][-1][0] for r in runs if r['ticks'][-1][2] is False])
        wake.append([label,len(runs),sum(r['same'] is True for r in runs),len(times),len(failed),
                     summary(times),max(failed,default='—')])
        for record in samples(sp,label):
            series = record['samples']
            if series:
                health.append([label,record['phase'] if re.fullmatch('resume-[0-6]|after-keyboard',record.get('phase','')) else '普通采样',len(series)]+[round(median(v),2) if v else '—' for v in
                    [numeric([r.get(k) for r in series]) for k in ('pss','ProcCpuUsage','fps','soc_thermal')]])
    for op,source,unit in [
        ('冷启动',cold_samples,'候选正文可见'),
        ('前后台恢复',lambda l: [(r['ticks'][-1][0],r['ticks'][-1][2]) for r in samples(resumes,l)],'输入框轮询上界'),
        ('打开侧栏',lambda l: [(r['upper_ms'],r['success']) for r in samples(slides,l)
                                if r['action']=='open' and 'iteration' in r],'手势和轮询上界')]:
        groups = [source(l) for l in ('base',tag)]
        if not any(groups):
            continue
        good = [numeric([n for n,ok in g if ok is True]) for g in groups]
        lost = [len(g)-len(v) for g,v in zip(groups,good)]
        matrix[op]=[' / '.join(str(len(g)) for g in groups),*map(summary,good),unit,
                    ' / '.join(map(str,lost)), '有失败' if any(lost) else '已采样' if all(groups) else '单侧采样']
    gateway = root/base/'gateway.json'
    verified = gateway.is_file() and json.loads(gateway.read_text()) == dict(
        owned=True,serve443=True,funnel=False,temporaryOnly=True,instanceChanged=True,healthy=True,sameSocket=True)
    cold_summary = ''
    extra = rows(base+'cold-extra')
    for build in builds:
        additional = samples(extra,build)
        if not additional:
            continue
        group = []
        for key in ['归档就绪','本机候选就绪','候选正文可见','发现节点就绪','原生身份核验','目录数据就绪','在线页已核对']:
            values = numeric([r.get(key) for r in additional if r.get('changed') is True and r.get('idle') is True])
            group.append([key,len(additional),len(values),len(additional)-len(values),
                          min(values,default='—'),summary(values),max(values,default='—')])
        cold_summary += ('<h3>普通包重复冷启动 · '+escape(build)+'</h3>'
                        '<p>同签名保留数据覆盖同一个安装包。确认进程变化、前台状态并关闭详细诊断。'
                        '本机正文从原生页面初始化计到首个有文字的消息行进入可见区，未计入应用进程创建、桌面图标点击和完整页面绘制。'
                        '目录与在线页从各自请求起点计时。数据与上表逐次记录重复，不累计。少于 20 例不报 P95。</p>'+
                        table('阶段|尝试|有记录|未取得|最小 ms|P50 / P95 ms|最大 ms',group))
    html = ('<p>无线 HDC · HarmonyOS 7.0。刷新率可变化。base 和 cand10 在原网关上测量。'+
            ('随后核对临时侧聊并重启，健康和转发目标通过复核。后续包使用新网关。' if verified else '未确认网关重启。')+
            '冷启动逐次列出，汇总只计有候选可见记录的启动，单位为毫秒。目录、在线页分别从各自发起时计时。工作会话随测量变化，不能把差异直接归因于包版本。</p>'+
            ''.join(final_cold(label) for label in builds)+startup_timeout()+
            block('逐次冷启动与安装结果',table('包与次序|同签名保留安装|归档就绪|候选就绪|本机正文可见|节点就绪|身份|目录|在线页',startup))+cold_summary+device_cold_path()+window_comparison()+
            device_resources(tag)+'<h3>连续回前台</h3>'+table('包|尝试|同进程|输入框出现|未出现|成功 P50 / P95 ms|最长失败观察 ms',wake)+
            '<p>Home 后等待 1.8 秒，启动原应用。定时读取控件树，计时包含无线调试开销。输入框存在不能证明允许发送。'
            '原版和 cand10 第二轮均在身份恢复后停留在重试页。暂停时重建工具行误清屏已用独立夹具复现。未将目录失败推断为线路中断。'
            '表内只统计成功上界，小于 20 个成功样本不报 P95。侧栏排除准备手势。详见 resume、stages、sidebar。</p>'+
            block('SmartPerf 分批中位数',table('包|批次|样本|PSS KiB|进程 CPU %|帧率|SoC 温度 °C',health)+
                  '<p>各批采样窗口短，静止页面无持续刷新需求。帧率无法代表首帧延迟。</p>'))
    online = {'W0':matrix}
    return html + device_network(builds) + device_profiles() + device_lab() + device_preflight(online) + read_pairs() + device_sessions(online) + device_streams(online) + device_body() + device_quiet() + prefix_layout() + device_clicks() + independent_delivery() + directory_lookup() + rollout_reads() + device_images(online) + device_startup() + device_node() + device_path(), online


def main():
    if not re.fullmatch(r'[0-9]{4}-[0-9]{2}-[0-9]{2}', args.date):
        raise ValueError('expected measurement date')
    versions = manifest()
    devices, matrix = device_results(args.evidence)
    preflight = matrix.get('W0',{}).get('发送前只读核验')
    html = payload(header(args.date),preflight)+network()+trace()+bench()+versions+sending()+delivery()+supplement()
    html += (Path(__file__).with_name('review.html').read_text()
             .replace('<!--devices-->', devices).replace('/*matrix*/{}', json.dumps(matrix)))
    (root/'report.html').write_text(html+'</main></html>')


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root', type=Path)
    parser.add_argument('--date', required=True)
    parser.add_argument('--base', required=True)
    parser.add_argument('--candidate', required=True)
    parser.add_argument('--base-hap', type=Path)
    parser.add_argument('--hap', type=Path)
    parser.add_argument('--evidence', help='test suffix with matching revision-<suffix> file')
    args = parser.parse_args()
    root = args.root
    main()
