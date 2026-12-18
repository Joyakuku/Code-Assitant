"""No user payload or external resources in the local report."""
from html import escape
import json
from statistics import median
from bench import write
from endurance import interrupted
from media import PROTOCOLS, LEVELS, cadence, quantiles

CASES = [
    'tsnet 双向 UDP','直连与中继路径','载荷与分片','持续数据报负载','Sunshine / Moonlight 重组',
    '四协议配对','业务竞争','窗口身份','单窗口采集','遮挡与锁屏','画面隔离','NVENC 编码',
    '零拷贝','单应用音频','Sunshine 采集适配','硬解能力','视频解码','连续渲染','分辨率与帧率',
    '温升与功耗','生命周期','应用注册','点击启动','触控','键盘','输入隔离','授权与撤销',
    '自由绘制','图片标注','主动发送','AI 请求草图','串流画面标注']


def table(head, rows):
    def cells(row, tag='td'):
        return '<tr>'+''.join('<'+tag+'>'+escape(str(x if x is not None else '—'))+'</'+tag+'>' for x in row)+'</tr>'
    return '<div><table><thead>'+cells(head,'th')+'</thead><tbody>'+''.join(map(cells,rows))+'</tbody></table></div>'


def compare(rows):
    """Source-matched diagnostic only. Never recommend from a smoke run."""
    out=[]
    for profile in range(8):
        subset=[r for r in rows if r['profile']==profile and not r['rate']]
        for proto in PROTOCOLS[1:]:
            pairs=[]
            for seq in range(3):
                pair=[r for r in subset if r['seq']==seq and r['protocol'] in ('https',proto)]
                if {r['protocol'] for r in pair}!={'https',proto} or len(pair)!=2 or len({(r['source'],r['level'],r['bytes'],r['seconds'],r['warm']) for r in pair})!=1:
                    continue
                if any(r['warm']!=10 or r['seconds']!=60 or 'failure' in r or r['summary']['errors']
                       or not r['summary']['ms'][1] for r in pair):
                    continue
                a,b=sorted(pair,key=lambda r:r['protocol']!='https')
                x,y=a['summary'],b['summary']
                pairs.append((100*(1-y['ms'][1]/x['ms'][1]),x['stalls'],y['stalls'],y['missed']-x['missed']))
            if len(pairs)==3:
                baseline=sum(p[1] for p in pairs)
                stall=round(100*(1-sum(p[2] for p in pairs)/baseline),1) if baseline else None
                delta=round(median(p[0] for p in pairs),1)
                out.append([profile,proto,delta,stall,sum(p[3] for p in pairs),
                            '历史样本达阈值' if delta>=20 or (stall is not None and stall>=30) else '未达阈值'])
    return out


def render(folder,state):
    def load(name,default):
        path=folder/name
        return json.loads(path.read_text()) if path.exists() else default
    data=folder/'transport.jsonl'
    rows=[json.loads(s) for s in data.read_text().splitlines()] if data.exists() else []
    sources=load('sources.json',[])
    device=load('device.json',{})
    runs=device.get('runs',[])
    detail={1:'库源码支持，未测真实私网',2:'未测，未将 DERP 区域当作路径证据',
            5:'源码支持，实验 XOR 与 Sunshine RS 不同',9:'niri 有指定窗口接口，未采集',
            15:'上游 Portal 默认采集显示器',26:'未证明窗口隔离，禁止注入',
            31:'实验工具不向会话写入，关联图片回复需单独验收'}
    if state.get('build',{}).get('stage'):
        detail[1]='测量副本固定目标拨号与回包校验通过内存替身，未测真实私网'
    if rows:
        detail[6]='合成网络 · 见逐组结果，未验证真机画质'
    if any(r['rate'] for r in rows):
        detail[3]='合成 IPv4 · MTU 1280，仅测不同载荷'
        detail[4]='合成负载 · 含协议开销，非私网带宽'
    if sources:
        detail[12]='合成编码 · 见编码器结果'
    if state.get('contracts'):
        detail.update({22:'离线白名单模型，未接 AI',27:'离线状态机及会话校验',
                       29:'合成底图、笔迹与像素校验',30:'附件存储回读，未调用模型'})
    if state.get('build',{}).get('sha256'):
        detail[28]='ArkUI 画布及导出已编译，未验证触控'
    if device.get('capabilities'):
        detail[16]='真机 API 枚举，见 device.json'
    if runs:
        detail[17]=detail[19]='真机逐帧取出，详见解码表'
        if any(r.get('surface') for r in runs):
            detail[18]='XComponent 提交实测，未测光学显示、丢弃过期帧和音画同步'
    if 'png' in device:
        detail[28]='真机合成笔迹、撤销与 PNG 自检'+('通过' if device['png'] else '失败')+'，未验证手写笔'
    kept=device.get('restore')=='kept'
    if device.get('restore'):
        detail[21]=('已保留测试包' if kept else '常规包恢复状态 '+device['restore'])+'，未完成生命周期矩阵'
    long_test=next((r for r in runs if r.get('seconds')==1800),None)
    if device.get('telemetry'):
        detail[20]='已采样电池与进程内存，未测芯片温度和独立解码功耗'
    if long_test:
        detail[20]=detail.get(20,'无资源采样')+'。30 分钟解码'+('通过' if long_test.get('passed') else '未通过')
    options=state.get('options',{})
    partial=None
    state.pop('partialEndurance',None)
    if (not long_test and options.get('signed_hap') and options.get('seconds')==1800
            and (folder/'frames.jsonl').exists()):
        try:
            partial,samples=interrupted(folder)
        except (ValueError,TypeError,KeyError,OSError):
            partial={'error':'invalid-frame-log'}
        state['partialEndurance']=partial
        if state['status']=='completed':
            state['status']='partial'
        detail[20]=detail.get(20,'无资源采样')+'。逐帧记录不完整，30 分钟未完成验收'
    if device.get('canvasMask')==15:
        detail[29]='真机合成底图、笔迹变化及撤销后逐像素还原'
    state['coverage']={f'E{i:02}':detail.get(i,'未验证') for i in range(1,33)}
    state['comparison']=compare(rows)
    state['rows']=len(rows)+len(runs)+int(bool(partial))
    state['failedGroups']=sum('failure' in r or r['summary']['errors']>0 for r in rows)
    state['failedGroups']+=sum(not r['complete'] or not r.get('passed',True) for r in runs)
    if 'png' in device:
        state['rows']+=1
        state['failedGroups']+=int(not device['png'])
    write(folder/'state.json',state)
    def line(r):
        m=r.get('summary',{})
        return ['S'+str(r['profile']) if r['profile'] else '无整形',r['protocol'],r['seq']+1,
                r['bytes'],r['rate'] or '视频',*m.get('ms',[None]*3),m.get('missed'),m.get('recovered'),
                m.get('stalls'),m.get('ipMbps'),r.get('failure') or ('中断' if m.get('errors') else '完成')]
    def section(title,head,items):
        return '<h2>'+title+'</h2>'+table(head,items) if items else ''
    status=escape(state['status'])
    incomplete='，另有 1 组长测记录不完整' if partial else ''
    text=f"""<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>单窗口串流与草图 · 实验记录</title><style>
body{{max-width:1150px;margin:4% auto;padding:0 20px;font:16px/1.6 system-ui;color:#183346;background:#f6f9fb}}
h1{{font-size:1.85rem}} h2{{font-size:1.2rem;margin:2em 0 .5em}}div{{overflow:auto}}
table{{background:white;border-collapse:collapse;min-width:100%;font-variant-numeric:tabular-nums}}
td,th{{border-bottom:1px solid #dbe4eb;padding:.45em .65em;text-align:left;white-space:nowrap}}th{{color:#075d51;background:#e1f2ee}}
p{{max-width:82ch}}small{{color:#425666}}a{{color:#006760}}strong{{color:#975000}}
</style><body><small>HARMONY · {escape(folder.name)} · {status}</small>
<h1>单窗口串流与双向草图</h1>
<p>传输 {len(rows)} 组，真机解码结果 {len(runs)} 组，<strong>{state['failedGroups']} 组异常{incomplete}</strong>。运行状态仅说明实验执行情况。
未授权采集和输入均未执行，暂不判定正式协议或端到端达标。</p>"""
    if rows:
        text+="""<p>模拟链路采用内存网络栈。延迟从计划发送时刻计至整帧重组及字节校验，含帧内节奏控制。超时和缺帧单列，未计入分位数。
卡顿按连续 200 ms 未收到完整帧估算。线路速率计入双向 IP 头、握手、预热及恢复开销。无整形也不代表真实 W0。
FEC 为每八片一份 XOR 校验。固定 GOP 循环，不含解码依赖和真实显示延迟。</p>"""
    if device.get('installationVerified'):
        text+='<p>签名测量包 '+escape(state.get('build',{}).get('version',''))+' · API '+str(int(device['api']))+'。'
        if device.get('sameIdentity') and device.get('updated'):
            text+='保数据覆盖已核实，安装身份和首次安装时间未变，更新时间已推进。'
        text+='</p>'
    if 'png' in device:
        text+='<p>草图自检<strong>'+('通过' if device['png'] else '失败')+'</strong>。'+('已保留测试版，原包已备份' if kept else '常规包恢复 '+escape(device.get('restore','未知')))+'。</p>'
    if device.get('collectorRecovered'):
        text+='<p>首次读取日志时参数冲突。采集器重新接入同一播放进程，原始异常保存在 state.json。</p>'
    if state.get('collectionStop')=='media-log-timeout':
        text+='<p>随后 Wi-Fi 调试连接中断，日志读取超时。媒体在平板本地播放。未重新启动测试。</p>'
    if state.get('workspaceReconnected'):
        text+='<p>重新连接后已从本机离线记录返回工作台。当前对话提示需在电脑端打开，未启动该对话。两种客户端的在线读取和附件发送仍待验证。</p>'
    if partial and 'error' in partial:
        text+='<p><strong>长测记录未通过格式或时序校验，未计算指标。</strong></p>'
    elif partial:
        x=partial
        text+='<h2>1080p60 · H.265 本地长测 · 逐帧证据不完整</h2>'
        if 'outputFps' in x:
            threshold='达到' if x['outputFps']>=57 else '未达到'
            text+=(f"<p>同次测量末段记录显示解码器正常结束（R,0），输出计数为 {x['expected']:,} 帧。"
                   f"末帧取出于 {samples[-1][2]/1e6:.3f} 秒，全程平均 <b>{x['outputFps']:.2f} FPS</b>，{threshold} 57 FPS 目标。"
                   "输出计数不能证明帧号完整或每帧均已上屏。</p>")
        else:
            text+='<p>缺少可核实全程帧率的正常结束记录，未推算整轮帧率。</p>'
        text+=(f"<p>已取得 {x['observed']:,} 条逐帧记录，覆盖 {100*x['observed']/x['expected']:.1f}%。"
               f"首段前、段间、末段后分别有 {x['before']:,}、{x['internal']:,}、{x['after']:,} 个帧号未观测。"
               "<strong>未观测区间不计为掉帧，也不能排除卡顿。30 分钟逐帧验收未完成。</strong></p>")
        text+=section('连续记录区间',['起始帧号','结束帧号','记录数','起始秒','结束秒','平均 FPS'],x['spans'][:50])
        if len(x['spans'])>50:
            text+='<p>只列前 50 段。全部区间见 state.json。</p>'
        text+=section('已观测帧耗时 · 毫秒',['阶段','P50','P95','P99'],
                      [['提交输入至可取出',*x['ms']],['提交显示',*x['submitMs']]])
        text+=(f"<p>仅统计连续帧号间隔，最长 {x['maxGapMs'] if x['maxGapMs'] is not None else '—'} ms，"
               f"达到 200 ms 的间隔有 {x['stalls']} 次。最大计划偏移 {x['maxOffsetMs']} ms。"
               "未测屏幕发光时间和网络端到端延迟。</p>")
    if long_test:
        text+='<h2>1080p60 · H.265 连续 30 分钟</h2>'
        text+='<p>目标为每秒至少 57 帧，要求帧号完整且解码器正常结束。实测 '+str(long_test['fps'])+' 帧/秒，判定<strong>'+('通过' if long_test.get('passed') else '未通过')+'</strong>。</p>'
    if long_test or (partial and 'error' not in partial):
        minutes=[[] for _ in range(30)]
        for frame in (long_test['samples'] if long_test else samples):
            minutes[frame[0]//3600].append(frame)
        text+='<p>按源帧号每 3600 帧分组。末帧偏移是输出可取时刻减去该帧按 60 FPS 计划的发送时刻，包含输入排队。它能揭示平均帧率掩盖的积压。未做主动丢帧追赶。</p>'
        text+=section('逐分钟 · 按输入帧号分组',['分钟','已记录','未观测' if partial else '缺帧','解码 P50','P95','P99','提交 P95','末帧偏移 ms'],
                      [[str(n+1)+(' · 部分' if group else ' · 无记录') if partial and len(group)<3600 else n+1,
                        len(group),3600-len(group),*quantiles([x[1]/1000 for x in group]),
                        quantiles([x[3]/1000 for x in group])[1],
                        round(group[-1][2]/1000-group[-1][0]*1000/60,2) if group else None]
                       for n,group in enumerate(minutes)])
    if device.get('telemetry'):
        telemetry=device['telemetry']
        text+=f"<h2>设备资源 · {len(telemetry)} 次采样</h2>"
        if all(r.get('chargingStatus')==1 for r in telemetry):
            text+='<p>全部采样点均在充电。</p>'
        ranges=[]
        for key,label in [('batteryC','电池温度 °C'),('capacity','电量 %'),('pssKiB','进程 PSS KiB')]:
            values=[r[key] for r in telemetry if r.get(key) is not None]
            if values:
                ranges.append([label,values[0],min(values),max(values),values[-1]])
        text+=section('采样范围',['指标','首次','最低','最高','末次'],ranges)
        text+='<p>电池温度取自 BatteryService。净电池功率按电压和瞬时电流估算，负数表示充电。充电期间不能推断应用耗电。PSS 为应用进程按比例计入共享页的内存。</p>'
        text+=section('资源采样',['秒','电量 %','电池 °C','电压 μV','电流 mA','电池净功率 W','PSS KiB'],
                      [[v.get(k) for k in ('seconds','capacity','batteryC','voltage','nowCurrent','batteryW','pssKiB')]
                       for v in device['telemetry']])
    text+=section('合成编码 · 进程总耗时含初始化',['编码器','档位','帧数','毫秒','字节','异常'],
                  [[s.get(k) for k in ['codec','level','frames','encodeMs','bytes','failure']] for s in sources])
    if device.get('capabilities'):
        text+=section('设备报告能力',['格式','宽度','硬解','低延迟','帧率'],
                      [[['AVC','HEVC','AV1'][v['codec']],[1280,1920,2560,3840][v['size']],v['hardware'],v['lowLatency'],v['rates']] for v in device['capabilities']])
    if runs:
        text+='<p>解码从提交输入开始，计至可取出解码帧。显示提交单独计时，未测屏幕发光延迟。帧率为输出帧数除以测试时长和最后一帧到达时间中的较大值。</p>'
    text+=section('真机解码 · 毫秒',['格式','档位','路径','时长目标 s','帧数','缺帧','帧/秒','间隔 ≥200 ms','最大间隔 ms','首帧','P50','P95','P99','去首秒 P95','显示提交 P95','返回码','完整'],
                  [['HEVC' if r['codec'] else 'AVC','L%d · %dp%d'%(r['level'],*LEVELS[r['level']-1][1:3]),
                    'XComponent' if r.get('surface') else '缓冲区',r.get('seconds'),len(r['samples']),r.get('missing'),r.get('fps'),r.get('stalls'),r.get('maxGapMs'),r.get('firstMs'),
                    *r['ms'],quantiles([x[1]/1000 for x in r['samples'] if x[0]>=LEVELS[r['level']-1][2]])[1],r['submitMs'][1] if r.get('surface') else None,r['result'],r['complete']] for r in runs])
    offsets=[]
    for run in runs:
        try:
            timing=cadence(run['samples'],LEVELS[run['level']-1][2])
        except ValueError:
            timing=None
        if timing:
            offsets.append(['HEVC' if run['codec'] else 'AVC',run['level'],
                'XComponent' if run.get('surface') else '缓冲区',timing['pairs'],
                timing['inputGapMs'][0],timing['outputGapMs'][0],
                timing['lastInputOffsetMs'],timing['lastOutputOffsetMs']])
    if offsets:
        text+='<p>根据取出时刻和在途时间反推输入时刻。仅比较连续帧号，跳过空记录与时序无效的组。末条偏移相对该帧的输入计划，不能推算真实呈现。</p>'
        text+=section('本地探针时序 · 毫秒',['格式','档位','路径','连续帧对','输入间隔 P50','取出间隔 P50','末条输入偏移','末条取出偏移'],offsets)
    text+=section('历史三轮配对 · 相对 HTTPS，画质与等带宽需另验',['档位','协议','P95 降幅 %','卡顿降幅 %','多缺帧','指标'],state['comparison'])
    for sweep,title in ((False,'视频传输 · 完整收帧延迟（毫秒）'),(True,'合成 UDP 负载 · 目标速率为 Mbps')):
        text+=section(title,['网络','协议','轮','载荷 B','目标','P50','P95','P99','缺帧','恢复片','卡顿','IP Mbps','状态'],
                      [line(r) for r in rows if bool(r['rate'])==sweep])
    if 'evidence' in state:
        text+='<h2>原始记录</h2><ul>'
        for item in state['evidence']:
            text+='<li><a href="../'+escape(item['run'])+'/report.html">'+escape(item['label'])+'</a> · '+escape(item['status'])+'</li>'
        text+='</ul>'
    text+=section('能力证据',['编号','实验','证据边界'],[[k,name,v] for (k,v),name in zip(state['coverage'].items(),CASES)])
    text+='<p>'+ ' · '.join(f'<a href="{n}">{n}</a>' for n in ['state.json','sources.json','transport.jsonl','device.json','frames.jsonl','recovered.json','measurement-only.hap','recovery.hap'] if (folder/n).exists())+'</p></body></html>'
    (folder/'report.html').write_text(text)
