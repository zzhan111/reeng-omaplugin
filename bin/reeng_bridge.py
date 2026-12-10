"""回听数据桥：在 Alma 本机运行的小进程。

职责（见 design/wireframes/12）：
  * 经私网 SSH 在 WIN 上运行 reeng_win.js：列音频块、取转写、读原声块；
  * 把音频块拼成片段（run），标出空档、无转写、只剩文字等状态；
  * 本机缓存（索引与转写按天、原声块按最近使用淘汰）；
  * 用 mpv 播放（变速不变调），对多个界面广播播放状态。

对外接口：$XDG_RUNTIME_DIR/io.github.zzhan111.reeng/bridge.sock 上的 JSON 行协议（仅本人可访问的 Unix 套接字，
不监听任何网络端口）。不写日志文件；标准错误只输出不含转写内容的诊断。
"""
import asyncio
import bisect
import datetime as dt
import hashlib
import json
import os
import re
import shutil
import signal
import stat
import sys
import time

VERSION = '0.2.0-beta.1'
LEGACY_PLUGIN_ID = 'io.github.zzhan111.recall'
PLUGIN_ID = 'io.github.zzhan111.reeng'
HERE = os.path.dirname(os.path.realpath(__file__))
CHUNK_MS = 30_000            # Screenpipe 音频块时长（WIN 上实测约 29.997 秒）
SEAM_MS = 2_000              # 块间缝 < 2 秒：视为无缝
MERGE_MS = 60_000            # 2–60 秒：仍算同一片段（片段内画缺口）；> 60 秒断开
PENDING_MS = 5 * 60_000      # 最近 5 分钟内、还没有转写的块：视为“转写中”
MIN_PLAYABLE = 2048          # 小于这个字节数的块视为写入中或损坏，不可播放
AUDIO_CACHE_LIMIT = 1 << 30  # 原声缓存上限 1 GB
MIX_CACHE_LIMIT = 256 << 20  # 混播窗口（两路叠好的 Opus）上限 256 MB
INDEX_KEEP_DAYS = 30         # 索引与转写缓存保留 30 天
FETCH_BATCH = 8
NAME_RE = re.compile(r'^([^\\/:*?"<>|]{1,200}) \((input|output)\)_(\d{4})-(\d{2})-(\d{2})_(\d{2})-(\d{2})-(\d{2})\.mp4$')
DATE_RE = re.compile(r'^\d{4}-\d{2}-\d{2}$')
SPEEDS = (0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0)


def log(*a):
    print('[reeng-bridge]', *a, file=sys.stderr, flush=True)


# ---------------------------------------------------------------- 配置与路径

def env(name, default):
    v = os.environ.get(name)
    if v not in (None, ''):
        return v
    if name.startswith('REENG_'):
        legacy = os.environ.get('RECALL_' + name[len('REENG_'):])
        if legacy not in (None, ''):
            return legacy
    return default


# WIN 连接设置：先看进程环境变量，再看本机配置文件（不随插件发布），都没有时用通用默认值。
# 配置文件：${XDG_CONFIG_HOME:-~/.config}/io.github.zzhan111.reeng/reeng.conf（可用 REENG_CONFIG 指到别处），
# 每行 KEY=VALUE，# 开头是注释；只认下面这几个键（同時相容歷史 RECALL_* 鍵與舊路徑）。每次连 WIN 前都重读，改完点“重试”即可生效。
WIN_KEYS = ('REENG_SSH_HOST', 'REENG_SSH_HOSTNAME', 'REENG_WIN_DATA_DIR', 'REENG_WIN_EXE', 'REENG_WIN_PORT')
_LEGACY_WIN_KEY_MAP = {
    'RECALL_SSH_HOST': 'REENG_SSH_HOST',
    'RECALL_SSH_HOSTNAME': 'REENG_SSH_HOSTNAME',
    'RECALL_WIN_DATA_DIR': 'REENG_WIN_DATA_DIR',
    'RECALL_WIN_EXE': 'REENG_WIN_EXE',
    'RECALL_WIN_PORT': 'REENG_WIN_PORT',
}
HOST_RE = re.compile(r'^[A-Za-z0-9_.@%+\[\]:][A-Za-z0-9_.@%+\[\]:-]{0,199}$')   # 不能以 - 开头（防止被当成 ssh 选项）


def config_path():
    base = env('XDG_CONFIG_HOME', os.path.expanduser('~/.config'))
    explicit = env('REENG_CONFIG', '')
    if explicit:
        return explicit
    primary = os.path.join(base, PLUGIN_ID, 'reeng.conf')
    legacy = os.path.join(base, LEGACY_PLUGIN_ID, 'recall.conf')
    if not os.path.exists(primary) and os.path.exists(legacy):
        return legacy
    return primary


def read_conf(path):
    """KEY=VALUE 文件 → {键: 值}；读不到就是空。值两边的成对引号会去掉。"""
    out = {}
    try:
        with open(path, encoding='utf-8') as f:
            text = f.read(65536)
    except OSError:
        return out
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith('#') or '=' not in line:
            continue
        k, v = (x.strip() for x in line.split('=', 1))
        if len(v) >= 2 and v[0] == v[-1] and v[0] in '"\'':
            v = v[1:-1]
        if k in WIN_KEYS:
            out[k] = v
        elif k in _LEGACY_WIN_KEY_MAP:
            out.setdefault(_LEGACY_WIN_KEY_MAP[k], v)
    return out


def win_settings():
    """当前的 WIN 连接设置；有问题时 error 非空（界面显示“未配置 WIN 连接”）。"""
    conf = read_conf(config_path())

    def get(k, default=''):
        v = env(k, '')
        return v if v != '' else conf.get(k, default)
    w = {'host': get('REENG_SSH_HOST'), 'host_name': get('REENG_SSH_HOSTNAME'),
         'data_dir': get('REENG_WIN_DATA_DIR'), 'exe': get('REENG_WIN_EXE'), 'port': 3030, 'error': ''}
    try:
        w['port'] = int(get('REENG_WIN_PORT', '3030'))
        if not 0 < w['port'] < 65536:
            raise ValueError
    except ValueError:
        w['error'] = 'REENG_WIN_PORT must be a port number'
    if not w['host']:
        w['error'] = f'REENG_SSH_HOST is not set (see {config_path()})'
    elif not HOST_RE.match(w['host']) or (w['host_name'] and not HOST_RE.match(w['host_name'])):
        w['error'] = 'REENG_SSH_HOST / REENG_SSH_HOSTNAME contain characters that are not allowed'
    for k in ('data_dir', 'exe'):
        if len(w[k]) > 260 or any(ord(ch) < 32 for ch in w[k]):
            w['error'] = f'{k} is not a valid path'
    return w


class Config:
    def __init__(self, demo=None):
        self.demo = demo  # None 或场景名
        suffix = '-demo' if demo else ''
        rt = env('XDG_RUNTIME_DIR', f'/tmp/reeng-{os.getuid()}')
        self.run_dir = env('REENG_RUN_DIR', os.path.join(rt, PLUGIN_ID + suffix))
        self.cache_dir = env('REENG_CACHE_DIR', os.path.join(os.path.expanduser('~/.cache'), PLUGIN_ID + suffix))
        self.sock = os.path.join(self.run_dir, 'bridge.sock')
        self.mpv_sock = os.path.join(self.run_dir, 'mpv.sock')
        self.ssh = env('REENG_SSH', '/usr/bin/ssh')
        self.ao = env('REENG_AO', '')          # 'null' = 静音输出（测试用）
        self.idle_exit = float(env('REENG_IDLE_EXIT', '900'))
        self.redact = env('REENG_REDACT', '') == '1'   # 截图验收用：转写换成圆点

    def ensure_dirs(self):
        for d in (self.run_dir, self.cache_dir, os.path.join(self.cache_dir, 'index'), os.path.join(self.cache_dir, 'audio'),
                  os.path.join(self.cache_dir, 'mix')):
            os.makedirs(d, mode=0o700, exist_ok=True)
            os.chmod(d, 0o700)


# ---------------------------------------------------------------- 时间

def now_ms():
    return int(time.time() * 1000)


def day_bounds(date):
    """本机时区的一天 → [开始, 结束) 毫秒。"""
    if not DATE_RE.match(date or ''):
        raise ValueError('bad date')
    d = dt.date.fromisoformat(date)
    a = dt.datetime(d.year, d.month, d.day).astimezone()
    b = (dt.datetime(d.year, d.month, d.day) + dt.timedelta(days=1)).astimezone()
    return int(a.timestamp() * 1000), int(b.timestamp() * 1000)


def date_of(ms):
    return dt.datetime.fromtimestamp(ms / 1000).astimezone().date().isoformat()


def dates_between(a, b):
    da, db = dt.date.fromisoformat(a), dt.date.fromisoformat(b)
    if db < da:
        da, db = db, da
    out = []
    while da <= db and len(out) < 400:
        out.append(da.isoformat())
        da += dt.timedelta(days=1)
    return out


# ---------------------------------------------------------------- 索引（纯函数，可单测）

def lane_of(io):
    return 'sys' if io == 'output' else 'mic'


def parse_name(n):
    m = NAME_RE.match(n or '')
    if not m:
        return None
    ts = dt.datetime(int(m[3]), int(m[4]), int(m[5]), int(m[6]), int(m[7]), int(m[8]), tzinfo=dt.timezone.utc)
    return {'dev': m[1], 'io': m[2], 'ts': int(ts.timestamp() * 1000)}


def build_day(date, raw, now, cached=frozenset(), cache_only=False):
    """把 WIN 的原始列表与转写拼成界面要的结构。

    raw = {files:[{n,io,ts,size,mt}], lines:[{f,ts,s,e,t,io,sp}]|None, pending:[names], txErr}
    返回值不含文件名与设备名（界面不需要）；chunks 只留在桥里供播放用。
    """
    start, end = day_bounds(date)
    files = [f for f in (raw.get('files') or []) if isinstance(f, dict) and parse_name(f.get('n'))]
    pending = set(raw.get('pending') or [])
    lines_raw = raw.get('lines')
    tx_ok = lines_raw is not None and not raw.get('txErr')
    chunks = {}
    newest = {}
    for f in files:
        ts = int(f['ts'])
        if ts + CHUNK_MS <= start or ts >= end:
            continue
        lane = lane_of(f.get('io'))
        c = {'id': f['n'], 'lane': lane, 's': ts, 'e': ts + CHUNK_MS, 'size': int(f.get('size') or 0),
             'mt': int(f.get('mt') or 0), 'n': 0, 'st': 'ok', 'c': f['n'] in cached}
        chunks[f['n']] = c
        if lane not in newest or ts > newest[lane]['s']:
            newest[lane] = c
    lines = []
    text_only = {}
    for ln in (lines_raw or []):
        try:
            ts = int(ln['ts'])
        except (KeyError, TypeError, ValueError):
            continue
        text = str(ln.get('t') or '').strip()
        name = str(ln.get('f') or '')
        lane = lane_of(ln.get('io'))
        s = ln.get('s')
        approx = not isinstance(s, (int, float))
        ms = ts + (0 if approx else int(float(s) * 1000))
        e = ln.get('e')
        ems = ts + int(float(e) * 1000) if isinstance(e, (int, float)) else ms + 2000
        if ms < start or ms >= end:
            continue
        c = chunks.get(name)
        if c is None:
            # 数据库里有转写，但录音目录里已经没有这个文件：只剩文字
            p = parse_name(name)
            cts = p['ts'] if p else ts
            c = text_only.get(name)
            if c is None:
                c = {'id': name, 'lane': lane, 's': cts, 'e': cts + CHUNK_MS, 'size': 0, 'mt': 0, 'n': 0,
                     'st': 'textonly', 'c': False}
                text_only[name] = c
        if text:
            c['n'] += 1
            lines.append({'ms': ms, 'e': max(ems, ms), 'lane': c['lane'], 'sp': str(ln.get('sp') or '')[:60],
                          't': text, 'ax': approx, '_c': c['id']})
    all_chunks = list(chunks.values()) + list(text_only.values())
    for c in all_chunks:
        if c['st'] == 'textonly':
            continue
        recent = now - c['s'] < PENDING_MS + CHUNK_MS
        if c['size'] < MIN_PLAYABLE:
            c['st'] = 'recording' if (recent and newest.get(c['lane']) is c) else 'broken'
        elif c['n'] == 0:
            if c['id'] in pending or (recent and tx_ok):
                c['st'] = 'pending'
            elif tx_ok:
                c['st'] = 'notext'
            else:
                c['st'] = 'unknown'   # 转写取不到：不知道有没有文字
    all_chunks.sort(key=lambda c: (c['lane'], c['s']))
    runs = []
    for lane in ('mic', 'sys'):
        cur = None
        for c in (x for x in all_chunks if x['lane'] == lane):
            if cur and c['s'] - cur['e'] <= MERGE_MS:
                if c['s'] - cur['e'] > SEAM_MS:
                    cur['notches'].append([cur['e'], c['s']])
                cur['chunks'].append(c)
                cur['e'] = max(cur['e'], c['e'])
            else:
                cur = {'lane': lane, 's': c['s'], 'e': c['e'], 'chunks': [c], 'notches': []}
                runs.append(cur)
    runs.sort(key=lambda r: (r['s'], r['lane']))
    line_by_chunk = {}
    for ln in lines:
        line_by_chunk.setdefault(ln['_c'], []).append(ln)
    out_runs = []
    for r in runs:
        key = f"{r['lane']}:{r['s']}"
        r['key'] = key
        n = 0
        title = ''
        for c in r['chunks']:
            for ln in line_by_chunk.get(c['id'], []):
                ln['run'] = key
                n += 1
                if not title and len(ln['t']) >= 2:
                    title = ln['t']
        spans = []
        for c in r['chunks']:
            if spans and spans[-1]['st'] == c['st'] and c['s'] - spans[-1]['e'] <= SEAM_MS:
                spans[-1]['e'] = c['e']
            else:
                spans.append({'s': c['s'], 'e': c['e'], 'st': c['st']})
        playable = [c for c in r['chunks'] if c['st'] not in ('textonly', 'broken', 'recording')]
        cached_n = sum(1 for c in playable if c['c'])
        out_runs.append({
            'key': key, 'lane': r['lane'], 's': r['s'], 'e': r['e'], 'n': n,
            'title': title[:80], 'spans': spans, 'notches': r['notches'],
            'playable': bool(playable) and not cache_only or (bool(playable) and cached_n > 0),
            'cachedFrac': round(cached_n / len(playable), 3) if playable else 0,
            'chunks': len(r['chunks']),
            'textonly': all(c['st'] == 'textonly' for c in r['chunks']),
            'notext': sum(1 for c in r['chunks'] if c['st'] == 'notext'),
            'pending': any(c['st'] in ('pending', 'recording') for c in r['chunks']),
            'unknown': any(c['st'] == 'unknown' for c in r['chunks']),
        })
    items = merge_items(out_runs)
    for ln in lines:
        ln.pop('_c', None)
    lines.sort(key=lambda x: (x['ms'], x['lane']))
    rec_ms = sum(c['e'] - c['s'] for c in all_chunks if c['st'] != 'textonly')
    return {
        'date': date, 'startMs': start, 'endMs': end,
        'runs': out_runs, 'items': items, 'lines': lines,
        # 段数按列表里的卡算（同一时段两路合成一张），有 / 无转写也按卡算，界面上“N 段 · M 段有转写”才对得上
        'stats': {'recMs': rec_ms, 'runs': len(out_runs), 'items': len(items),
                  'withText': sum(1 for it in items if it['n'] > 0),
                  'noText': sum(1 for it in items if it['n'] == 0 and not it['textonly']),
                  'lines': len(lines)},
        'txOk': tx_ok,
        '_chunks': all_chunks,
    }


def merge_items(runs):
    """同一时段的片段合并为一张卡：时间上相互重叠的片段（不论哪一路）归成一组。

    一段长的麦克风录音里夹着几段系统声时，它们都归到同一张卡，而不是各占一张、在列表里重叠。
    runs 已按开始时间排序；同一路的两个片段之间隔着 > 60 秒，不会重叠。"""
    items = []
    for r in sorted(runs, key=lambda x: (x['s'], x['lane'])):
        it = items[-1] if items and r['s'] < items[-1]['e'] else None
        if it is None:
            items.append({'key': r['key'], 'lanes': [r['lane']], 'runs': [r['key']], 's': r['s'], 'e': r['e'],
                          'n': r['n'], 'title': r['title'], 'textonly': r['textonly'], 'playable': r['playable'],
                          'pending': r['pending'], 'unknown': r['unknown']})
            continue
        if r['lane'] not in it['lanes']:
            it['lanes'].append(r['lane'])
        it['runs'].append(r['key'])
        it['e'] = max(it['e'], r['e'])
        it['n'] += r['n']
        it['title'] = it['title'] or r['title']
        it['textonly'] = it['textonly'] and r['textonly']
        it['playable'] = it['playable'] or r['playable']
        it['pending'] = it['pending'] or r['pending']
        it['unknown'] = it['unknown'] or r['unknown']
    for it in items:
        it['lanes'].sort()
    return items


def plan_mix(chunks, s, e):
    """两路同时段混播的播放计划（纯函数，可单测）。

    把 [s, e) 里两路可播放的块按真实时间切成 ≤ 30 秒的窗口；每个窗口列出要叠在一起的块、
    块内起点（off）、在窗口里的位置（at）和长度（dur），单位毫秒。两路都没有声音、超过 2 秒的空档
    会被跳过，与单路播放跳过片段内缺口的做法一致。窗口 id 由内容决定，同样的块得到同样的 id，
    混好的文件可以缓存复用。"""
    cs = sorted((c for c in chunks if c['e'] > s and c['s'] < e), key=lambda c: (c['s'], c['lane']))
    starts = [c['s'] for c in cs]
    union = []
    for c in cs:
        a, b = max(c['s'], s), min(c['e'], e)
        if union and a - union[-1][1] <= SEAM_MS:
            union[-1][1] = max(union[-1][1], b)
        else:
            union.append([a, b])
    out = []
    for a, b in union:
        t = a
        while t < b:
            w1 = min(b, t + CHUNK_MS)
            if b - w1 < 1000:      # 不留不到 1 秒的尾巴，并进最后一个窗口
                w1 = b
            parts = []
            lo_i = bisect.bisect_left(starts, t - 2 * CHUNK_MS)
            hi_i = bisect.bisect_left(starts, w1)
            for c in cs[lo_i:hi_i]:
                lo, hi = max(c['s'], t), min(c['e'], w1)
                if hi - lo >= 20:
                    parts.append({'id': c['id'], 'lane': c['lane'], 'off': lo - c['s'], 'at': lo - t, 'dur': hi - lo})
            parts.sort(key=lambda p: (p['lane'], p['at']))
            sig = json.dumps([t, w1, [(p['id'], p['off'], p['at'], p['dur']) for p in parts]], ensure_ascii=True)
            out.append({'id': 'mix:' + hashlib.sha1(sig.encode()).hexdigest()[:24], 's': t, 'e': w1,
                        'parts': parts, 'lanes': sorted({p['lane'] for p in parts}), 'st': 'ok'})
            t = w1
    return out


def mix_args(win, paths, out):
    """把一个窗口的几块叠成一个 Opus 文件的 ffmpeg 参数。paths: 块 id → 本机路径（缺的块跳过）。"""
    parts = [p for p in win['parts'] if p['id'] in paths]
    w = (win['e'] - win['s']) / 1000
    args = ['ffmpeg', '-v', 'error', '-nostdin', '-y']
    graph = []
    for i, p in enumerate(parts):
        args += ['-ss', f"{p['off'] / 1000:.3f}", '-t', f"{p['dur'] / 1000:.3f}", '-i', paths[p['id']]]
        graph.append(f"[{i}:a]aformat=sample_rates=48000:channel_layouts=mono,adelay=delays={int(p['at'])}:all=1[a{i}]")
    tail = f"apad=whole_dur={w:.3f},atrim=end={w:.3f}[out]"
    if len(parts) > 1:
        # 两路相加（不按路数压低音量），再用限幅器防止同时大声时削顶
        graph.append(''.join(f'[a{i}]' for i in range(len(parts)))
                     + f"amix=inputs={len(parts)}:normalize=0:duration=longest,alimiter=limit=0.95:level=false:latency=true,"
                     + tail)
    else:
        graph.append('[a0]' + tail)
    return args + ['-filter_complex', ';'.join(graph), '-map', '[out]', '-c:a', 'libopus', '-b:a', '40k',
                   '-f', 'ogg', out]


REDACT_KEYS = ('t', 'title', 'sp')


def redact(obj):
    """REENG_REDACT=1：把发给界面的转写、标题和说话人换成等长的圆点（截图、录屏验收用）。"""
    if isinstance(obj, dict):
        return {k: (re.sub(r'\S', '•', v) if k in REDACT_KEYS and isinstance(v, str) else redact(v))
                for k, v in obj.items()}
    if isinstance(obj, list):
        return [redact(v) for v in obj]
    return obj


def public_day(built):
    return {k: v for k, v in built.items() if not k.startswith('_')}


def days_summary(stamps, dates):
    """[(ts, isOutput)] → {date: {sec, mic, sys}}"""
    out = {d: {'sec': 0, 'mic': 0, 'sys': 0} for d in dates}
    for ts, is_out in stamps:
        d = date_of(int(ts))
        if d in out:
            out[d]['sec'] += CHUNK_MS // 1000
            out[d]['sys' if is_out else 'mic'] += 1
    return out


def snippet(text, q, width=90):
    if not q:
        return text[:width]
    i = text.casefold().find(q.casefold())
    if i < 0 or len(text) <= width:
        return text[:width]
    a = max(0, i - width // 3)
    s = text[a:a + width]
    return ('…' if a > 0 else '') + s + ('…' if a + width < len(text) else '')


# ---------------------------------------------------------------- 本机缓存

class Store:
    def __init__(self, cfg):
        self.cfg = cfg
        self.idx = os.path.join(cfg.cache_dir, 'index')
        self.aud = os.path.join(cfg.cache_dir, 'audio')
        self.mixd = os.path.join(cfg.cache_dir, 'mix')

    def _write(self, path, data):
        tmp = path + '.tmp'
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, 'wb') as f:
            f.write(data)
        os.replace(tmp, path)

    def save_day(self, date, raw):
        self._write(os.path.join(self.idx, date + '.json'), json.dumps(raw, ensure_ascii=False).encode())

    def load_day(self, date):
        try:
            with open(os.path.join(self.idx, date + '.json'), 'rb') as f:
                return json.loads(f.read())
        except (OSError, ValueError):
            return None

    def cached_dates(self):
        try:
            return sorted(n[:-5] for n in os.listdir(self.idx) if DATE_RE.match(n[:-5] if n.endswith('.json') else ''))
        except OSError:
            return []

    def save_days(self, summary):
        self._write(os.path.join(self.idx, 'days.meta'), json.dumps(summary).encode())

    def load_days(self):
        try:
            with open(os.path.join(self.idx, 'days.meta'), 'rb') as f:
                return json.loads(f.read())
        except (OSError, ValueError):
            return {}

    def audio_path(self, name):
        return os.path.join(self.aud, hashlib.sha1(name.encode()).hexdigest() + '.mp4')

    def has_audio(self, name):
        return os.path.exists(self.audio_path(name))

    def put_audio(self, name, data):
        p = self.audio_path(name)
        self._write(p, data)
        return p

    def touch(self, name):
        try:
            os.utime(self.audio_path(name))
        except OSError:
            pass

    def mix_path(self, wid):
        return os.path.join(self.mixd, hashlib.sha1(wid.encode()).hexdigest() + '.ogg')

    def cached_set(self, names):
        return frozenset(n for n in names if self.has_audio(n))

    def prune(self, keep=()):
        try:
            ents = [(e.stat().st_mtime, e.stat().st_size, e.path) for e in os.scandir(self.aud) if e.name.endswith('.mp4')]
        except OSError:
            return
        total = sum(s for _, s, _ in ents)
        keep_paths = {self.audio_path(n) for n in keep}
        for mt, size, path in sorted(ents):
            if total <= AUDIO_CACHE_LIMIT:
                break
            if path in keep_paths:
                continue
            try:
                os.remove(path)
                total -= size
            except OSError:
                pass
        try:
            mixes = sorted((e.stat().st_mtime, e.stat().st_size, e.path) for e in os.scandir(self.mixd) if e.name.endswith('.ogg'))
        except OSError:
            mixes = []
        total = sum(sz for _, sz, _ in mixes)
        for _, size, path in mixes:
            if total <= MIX_CACHE_LIMIT:
                break
            try:
                os.remove(path)
                total -= size
            except OSError:
                pass
        cutoff = (dt.date.today() - dt.timedelta(days=INDEX_KEEP_DAYS)).isoformat()
        for d in self.cached_dates():
            if d < cutoff:
                try:
                    os.remove(os.path.join(self.idx, d + '.json'))
                except OSError:
                    pass


# ---------------------------------------------------------------- WIN 访问

class WinError(Exception):
    def __init__(self, code, message=''):
        super().__init__(message or code)
        self.code = code
        self.message = message or code


class WinBackend:
    """每次请求：ssh … 'node -'，把 reeng_win.js（注入 JSON 请求）送进标准输入。"""

    def __init__(self, cfg):
        self.cfg = cfg
        with open(os.path.join(HERE, 'reeng_win.js'), encoding='utf-8') as f:
            self.script = f.read()
        self.sem = asyncio.Semaphore(2)
        self.last_err = ''

    def ssh_args(self, w=None):
        """w = win_settings()。设了 REENG_SSH_HOSTNAME 时直连那个地址（不走 ssh 配置里的代理），
        否则按用户自己的 ssh 配置解析 REENG_SSH_HOST。"""
        w = w or win_settings()
        direct = ['-oProxyCommand=none', f"-oHostName={w['host_name']}"] if w['host_name'] else []
        return [self.cfg.ssh, '-T', *direct, '-oStrictHostKeyChecking=yes',
                '-oBatchMode=yes', '-oConnectTimeout=8', '-oServerAliveInterval=15', '-oServerAliveCountMax=2',
                '-oClearAllForwardings=yes', *self.mux_args(), '-oLogLevel=ERROR', '--', w['host'], 'node -']

    def mux_args(self):
        """不复用 SSH 连接（ControlMaster=no），每个请求自己建连接。

        实测（scripts/e2e/probe_mux_hang.py）：经 ControlMaster 复用同一条连接同时发几个请求时，偶尔有一个
        卡到超时（约 1/20 到 1/40，每次卡 40 秒），界面就迟迟载不进当天、状态闪成离线；不复用时没有卡住，
        单个请求只慢 0.3–1 秒。这样也不再有控制套接字路径过长的问题。"""
        return ['-oControlMaster=no', '-oControlPath=none']

    def _program(self, req, w=None):
        w = w or win_settings()
        req = dict(req)
        req['conf'] = {'dataDir': w['data_dir'], 'exe': w['exe'], 'port': w['port']}
        return self.script.replace('/*@@REQ@@*/null', json.dumps(req, ensure_ascii=True), 1).encode()

    async def _run(self, req, timeout):
        w = win_settings()
        if w['error']:
            raise WinError('config', w['error'])
        async with self.sem:
            try:
                p = await asyncio.create_subprocess_exec(
                    *self.ssh_args(w), stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
                    stderr=asyncio.subprocess.PIPE, start_new_session=True)
            except OSError as e:
                raise WinError('offline', f'ssh: {e.strerror}')
            try:
                out, err = await asyncio.wait_for(p.communicate(self._program(req, w)), timeout)
            except asyncio.TimeoutError:
                try:
                    p.kill()
                except ProcessLookupError:
                    pass
                raise WinError('offline', 'timeout')
            self.last_err = next((l for l in err.decode(errors='replace').splitlines()
                                  if l.strip() and 'post-quantum' not in l and 'store now' not in l
                                  and 'openssh.com/pq' not in l), '')
            if p.returncode == 255:
                msg = next((l for l in err.decode(errors='replace').splitlines() if l.strip() and 'post-quantum' not in l
                            and 'store now' not in l and 'openssh.com/pq' not in l), 'ssh failed')
                raise WinError('offline', msg[:160])
            return out, p.returncode

    async def call(self, req, timeout=30):
        out, rc = await self._run(req, timeout)
        line = out.decode('utf-8', errors='replace').strip().splitlines()
        if not line:
            raise WinError('win', f'empty response (rc={rc}): {self.last_err[:120]}')
        try:
            res = json.loads(line[-1])
        except ValueError:
            raise WinError('win', 'bad response')
        if not res.get('ok'):
            e = res.get('error') or {}
            raise WinError(str(e.get('code') or 'win'), str(e.get('message') or ''))
        return res['data']

    async def fetch(self, names, timeout=60):
        out, rc = await self._run({'op': 'fetch', 'names': list(names)}, timeout)
        return parse_frames(out)


def parse_frames(buf):
    """@@FILE {json}\n<bytes> … @@END → {name: bytes | WinError}"""
    res = {}
    i = 0
    while i < len(buf):
        j = buf.find(b'\n', i)
        if j < 0:
            break
        head = buf[i:j]
        if head.startswith(b'@@END'):
            break
        if head.startswith(b'{'):   # 整体错误
            try:
                e = json.loads(head).get('error') or {}
            except ValueError:
                e = {}
            raise WinError(str(e.get('code') or 'win'), str(e.get('message') or ''))
        if not head.startswith(b'@@FILE '):
            raise WinError('win', 'bad frame')
        meta = json.loads(head[7:])
        size = int(meta.get('size') or 0)
        name = str(meta.get('n') or '')
        body = buf[j + 1:j + 1 + size]
        if meta.get('err'):
            res[name] = WinError('audio-' + str(meta['err']))
        elif len(body) != size:
            res[name] = WinError('audio-truncated')
        else:
            res[name] = body
        i = j + 1 + size
    return res


# ---------------------------------------------------------------- 数据桥核心

class Bridge:
    def __init__(self, cfg, backend):
        self.cfg = cfg
        self.backend = backend
        self.store = Store(cfg)
        self.days = {}          # date → built（含 _chunks）
        self.clients = set()
        self.status = {'win': 'unknown', 'code': '', 'message': '', 'lastSync': None, 'lastAudio': None,
                       'checkedAt': None, 'demo': cfg.demo or ''}
        self.player = Player(self)
        self.last_activity = time.monotonic()
        self.fetch_locks = {}

    # ----- 状态
    def now(self):
        return self.backend.now() if hasattr(self.backend, 'now') else now_ms()

    def set_status(self, win, code='', message='', health=None):
        st = dict(self.status)
        st.update(win=win, code=code, message=message, checkedAt=now_ms())
        if win == 'online':
            st['lastSync'] = now_ms()
        if health:
            st['lastAudio'] = health.get('lastAudio')
            st['winHealth'] = health.get('status')
        if st != self.status:
            self.status = st
            self.emit('status', st)

    def status_view(self):
        st = dict(self.status)
        la = st.get('lastAudio')
        st['stalledMin'] = int((self.now() - la) / 60000) if (la and st['win'] == 'online') else None
        st['now'] = self.now()
        return st

    def emit(self, event, data):
        if self.cfg.redact:
            data = redact(data)
        msg = (json.dumps({'event': event, 'data': data}, ensure_ascii=False) + '\n').encode()
        for w in list(self.clients):
            try:
                w.write(msg)
            except Exception:
                self.clients.discard(w)

    def _record_error(self, e):
        if isinstance(e, WinError):
            if e.code == 'config':
                self.set_status('unconfigured', e.code, e.message)
            elif e.code == 'offline':
                self.set_status('offline', e.code, e.message)
            else:
                self.set_status('error', e.code, e.message)

    # ----- 命令
    async def cmd_hello(self, a):
        return {'version': VERSION, 'demo': self.cfg.demo or '', 'now': self.now(), 'status': self.status_view(),
                'player': self.player.view()}

    async def cmd_status(self, a):
        try:
            h = await self.backend.call({'op': 'health'}, timeout=15)
            self.set_status('online', health=h)
        except WinError as e:
            if e.code in ('offline', 'config'):
                self._record_error(e)
            else:
                # SSH 通了，但 Screenpipe 服务有问题
                self.set_status('error', e.code, e.message)
        return self.status_view()

    async def cmd_days(self, a):
        dates = dates_between(a.get('from'), a.get('to'))
        start, _ = day_bounds(dates[0])
        _, end = day_bounds(dates[-1])
        cached = self.store.load_days()
        try:
            data = await self.backend.call({'op': 'list', 'from': start - CHUNK_MS, 'to': end, 'tsOnly': True}, timeout=20)
            summ = days_summary(data.get('files') or [], dates)
            cached.update(summ)
            self.store.save_days(cached)
            self.set_status('online')
            return {'days': summ, 'source': 'win'}
        except WinError as e:
            self._record_error(e)
            return {'days': {d: cached[d] for d in dates if d in cached}, 'source': 'cache',
                    'error': {'code': e.code, 'message': e.message}}

    async def load_day(self, date, refresh=True):
        """返回 built（含 _chunks）。优先 WIN；失败时退回缓存。"""
        raw, source, err = None, 'win', None
        if refresh:
            start, end = day_bounds(date)
            try:
                raw = await self.backend.call({'op': 'day', 'from': start - CHUNK_MS, 'to': end}, timeout=40)
                raw['fetchedAt'] = now_ms()
                health = raw.pop('health', None)
                if raw.get('txErr'):
                    self.set_status('error', raw['txErr'].get('code', 'win'), raw['txErr'].get('message', ''), health)
                    prev = self.store.load_day(date)
                    if prev and prev.get('lines') is not None:
                        # 转写取不到时，沿用缓存里的转写，列表仍用最新的
                        raw['lines'] = prev['lines']
                        raw['linesFromCache'] = True
                else:
                    self.set_status('online', health=health)
                self.store.save_day(date, raw)
            except WinError as e:
                self._record_error(e)
                err = {'code': e.code, 'message': e.message}
                raw = None
        if raw is None:
            raw = self.store.load_day(date)
            source = 'cache'
            if raw is None:
                raw = {'files': [], 'lines': None, 'pending': []}
                source = 'none'
        names = [f.get('n') for f in raw.get('files') or [] if isinstance(f, dict)]
        cache_only = source != 'win'
        built = build_day(date, raw, self.now(), self.store.cached_set(names), cache_only=cache_only)
        built['source'] = source
        built['fetchedAt'] = raw.get('fetchedAt')
        built['error'] = err
        tx_err = raw.get('txErr') if source == 'win' else None
        built['txError'] = tx_err
        built['linesFromCache'] = bool(raw.get('linesFromCache'))
        built['status'] = self.status_view()
        self.days[date] = built
        return built

    async def cmd_day(self, a):
        date = a.get('date')
        built = await self.load_day(date, refresh=not a.get('cacheOnly'))
        return public_day(built)

    async def cmd_search(self, a):
        q = str(a.get('q') or '').strip()[:200]
        if not q:
            return {'q': q, 'groups': [], 'total': 0, 'remote': 'skipped'}
        dates = dates_between(a.get('from'), a.get('to'))
        src = a.get('src') or 'all'
        hits = {}

        def add(date, ms, lane, sp, text, origin):
            if src != 'all' and lane != src:
                return
            key = (ms // 500, lane)
            if key not in hits:
                hits[key] = {'date': date, 'ms': ms, 'lane': lane, 'sp': sp, 't': snippet(text, q), 'from': origin}

        qf = q.casefold()
        for d in dates:   # ① 本地即时
            raw = self.store.load_day(d)
            if not raw or not raw.get('lines'):
                continue
            for ln in raw['lines']:
                t = str(ln.get('t') or '')
                if qf in t.casefold():
                    s = ln.get('s')
                    ms = int(ln['ts']) + (int(float(s) * 1000) if isinstance(s, (int, float)) else 0)
                    if date_of(ms) == d:
                        add(d, ms, lane_of(ln.get('io')), str(ln.get('sp') or ''), t.strip(), 'local')
        remote = 'ok'
        start, _ = day_bounds(dates[0])
        _, end = day_bounds(dates[-1])
        try:  # ② WIN 端全文检索
            data = await self.backend.call({'op': 'search', 'q': q, 'from': start, 'to': end}, timeout=25)
            for ln in data.get('lines') or []:
                s = ln.get('s')
                try:
                    ms = int(ln['ts']) + (int(float(s) * 1000) if isinstance(s, (int, float)) else 0)
                except (KeyError, TypeError, ValueError):
                    continue
                t = str(ln.get('t') or '').strip()
                if t:
                    add(date_of(ms), ms, lane_of(ln.get('io')), str(ln.get('sp') or ''), t, 'win')
        except WinError as e:
            self._record_error(e)
            remote = 'failed'
        groups = {}
        for h in hits.values():
            groups.setdefault(h['date'], []).append(h)
        out = [{'date': d, 'hits': sorted(v, key=lambda x: x['ms'])} for d, v in sorted(groups.items(), reverse=True)]
        return {'q': q, 'groups': out, 'total': len(hits), 'remote': remote, 'src': src}

    async def ensure_audio(self, chunks):
        """确保这些块在本机缓存里；返回 {name: path | WinError}"""
        need = [c['id'] for c in chunks if not self.store.has_audio(c['id'])]
        res = {}
        for c in chunks:
            if self.store.has_audio(c['id']):
                self.store.touch(c['id'])
                res[c['id']] = self.store.audio_path(c['id'])
        for i in range(0, len(need), FETCH_BATCH):
            batch = need[i:i + FETCH_BATCH]
            try:
                got = await self.backend.fetch(batch)
                self.set_status('online')
            except WinError as e:
                self._record_error(e)
                for n in batch:
                    res[n] = e
                continue
            for n in batch:
                v = got.get(n, WinError('audio-missing'))
                if isinstance(v, bytes):
                    res[n] = self.store.put_audio(n, v)
                    for d in self.days.values():
                        for c in d['_chunks']:
                            if c['id'] == n:
                                c['c'] = True
                else:
                    res[n] = v
        self.store.prune(keep=[c['id'] for c in chunks])
        return res

    async def ensure_units(self, units):
        """播放队列里的单位：原声块直接取；混播窗口先取它用到的两路块，再用 ffmpeg 叠成一个文件。
        返回 {单位 id: 本机路径 | WinError}。一路取不到时，用另一路照常播（不让整段失败）。"""
        plain = [u for u in units if 'parts' not in u]
        res = await self.ensure_audio(plain) if plain else {}
        mixes = [u for u in units if 'parts' in u]
        if not mixes:
            return res
        src = {}
        for w in mixes:
            for p in w['parts']:
                src.setdefault(p['id'], p['_c'])
        got = await self.ensure_audio(list(src.values())) if src else {}
        for w in mixes:
            res[w['id']] = await self.mix_window(w, got)
        return res

    async def mix_window(self, w, got):
        out = self.store.mix_path(w['id'])
        if os.path.exists(out):
            try:
                os.utime(out)
            except OSError:
                pass
            return out
        paths = {p['id']: got[p['id']] for p in w['parts'] if isinstance(got.get(p['id']), str)}
        if not paths:
            errs = [got.get(p['id']) for p in w['parts'] if isinstance(got.get(p['id']), WinError)]
            return errs[0] if errs else WinError('audio-missing')
        tmp = out + '.part'
        try:
            p = await asyncio.create_subprocess_exec(*mix_args(w, paths, tmp), stdin=asyncio.subprocess.DEVNULL,
                                                     stdout=asyncio.subprocess.DEVNULL,
                                                     stderr=asyncio.subprocess.DEVNULL, start_new_session=True)
        except OSError:
            return WinError('decode', 'ffmpeg missing')
        try:
            rc = await asyncio.wait_for(p.wait(), 30)
        except asyncio.TimeoutError:
            try:
                p.kill()
            except ProcessLookupError:
                pass
            rc = -1
        if rc != 0 or not os.path.exists(tmp):
            try:
                os.remove(tmp)
            except OSError:
                pass
            return WinError('decode', 'mix failed')
        os.chmod(tmp, 0o600)
        os.replace(tmp, out)
        return out

    # 播放
    async def cmd_play(self, a):
        return await self.player.play(a.get('date'), int(a.get('ms') or 0), a.get('lane'), a.get('lanes'),
                                      bool(a.get('onlyText')))

    async def cmd_pause(self, a):
        return await self.player.set_pause(True)

    async def cmd_resume(self, a):
        return await self.player.set_pause(False)

    async def cmd_toggle(self, a):
        return await self.player.toggle()

    async def cmd_seek(self, a):
        return await self.player.seek(int(a.get('ms') or 0))

    async def cmd_seekRel(self, a):
        return await self.player.seek_rel(int(a.get('deltaMs') or 0))

    async def cmd_speed(self, a):
        return await self.player.set_speed(float(a.get('rate') or 1.0))

    async def cmd_mute(self, a):
        return await self.player.set_mute(bool(a.get('on')))

    async def cmd_continuous(self, a):
        self.player.continuous = bool(a.get('on'))
        self.player.broadcast()
        return self.player.view()

    async def cmd_stop(self, a):
        return await self.player.stop()

    async def cmd_player(self, a):
        return self.player.view()

    async def cmd_jumpRun(self, a):
        return await self.player.jump_run(int(a.get('dir') or 1))

    async def dispatch(self, cmd, args):
        fn = getattr(self, 'cmd_' + str(cmd), None)
        if fn is None:
            raise WinError('bad', 'unknown command')
        self.last_activity = time.monotonic()
        return await fn(args if isinstance(args, dict) else {})


# ---------------------------------------------------------------- mpv 播放

class Player:
    def __init__(self, bridge):
        self.b = bridge
        self.proc = None
        self.reader = None
        self.writer = None
        self.req = 0
        self.waiters = {}
        self.queue = []          # 当前片段内可播的块
        self.base = 0            # mpv 播放列表第 0 项对应 queue 的下标
        self.loaded = 0          # 已送进 mpv 的块数
        self.cur = 0             # 当前块（queue 下标）
        self.tpos = 0.0
        self.date = None
        self.run = None
        self.lanes = None
        self.only_text = False
        self.state = 'idle'
        self.speed = 1.0
        self.muted = False
        self.continuous = True
        self.error = None
        self.toast = None
        self.last_emit = 0.0
        self.busy = asyncio.Lock()
        self.feeding = False
        self.gen = 0

    # ---- mpv 进程与 IPC
    async def ensure(self):
        if self.proc and self.proc.returncode is None and self.writer:
            return
        path = self.b.cfg.mpv_sock
        try:
            os.unlink(path)
        except FileNotFoundError:
            pass
        args = ['mpv', '--idle=yes', '--no-video', '--no-terminal', '--config=no', f'--input-ipc-server={path}',
                '--gapless-audio=weak', '--prefetch-playlist=yes', '--audio-display=no', '--keep-open=no',
                '--save-position-on-quit=no', '--volume=100']
        if self.b.cfg.ao:
            args.append(f'--ao={self.b.cfg.ao}')
        self.proc = await asyncio.create_subprocess_exec(*args, stdin=asyncio.subprocess.DEVNULL,
                                                         stdout=asyncio.subprocess.DEVNULL,
                                                         stderr=asyncio.subprocess.DEVNULL, start_new_session=True)
        for _ in range(60):
            if os.path.exists(path):
                try:
                    self.reader, self.writer = await asyncio.open_unix_connection(path)
                    break
                except OSError:
                    pass
            await asyncio.sleep(0.05)
        else:
            raise WinError('player', 'mpv did not start')
        os.chmod(path, 0o600)
        asyncio.get_running_loop().create_task(self._read())
        for i, prop in enumerate(('time-pos', 'pause', 'playlist-pos', 'idle-active', 'speed', 'mute'), 1):
            await self.cmd('observe_property', i, prop)

    async def _read(self):
        reader = self.reader
        while True:
            try:
                line = await reader.readline()
            except Exception:
                break
            if not line:
                break
            try:
                msg = json.loads(line)
            except ValueError:
                continue
            rid = msg.get('request_id')
            if rid in self.waiters:
                self.waiters.pop(rid).set_result(msg)
                continue
            if msg.get('event') == 'property-change':
                await self._prop(msg.get('name'), msg.get('data'))
            elif msg.get('event') == 'end-file' and msg.get('reason') == 'error':
                self.error = {'code': 'decode', 'message': 'local playback failed'}
                self.state = 'error'
                self.broadcast(force=True)
        self.writer = None

    async def cmd(self, *args):
        if not self.writer:
            raise WinError('player', 'mpv not connected')
        self.req += 1
        rid = self.req
        fut = asyncio.get_running_loop().create_future()
        self.waiters[rid] = fut
        self.writer.write((json.dumps({'command': list(args), 'request_id': rid}) + '\n').encode())
        await self.writer.drain()
        try:
            res = await asyncio.wait_for(fut, 5)
        except asyncio.TimeoutError:
            self.waiters.pop(rid, None)
            raise WinError('player', 'mpv timeout')
        if res.get('error') not in (None, 'success'):
            raise WinError('player', str(res.get('error')))
        return res.get('data')

    async def _prop(self, name, data):
        # 换段“载入中”时 mpv 里还是旧文件（或刚换上的新文件还没开播），它的进度和播放列表位置都不属于新的
        # 播放计划：忽略，免得把新起点覆盖成“新窗口开头 + 旧文件进度”（scripts/e2e/probe_switch_pos.py）
        if self.state == 'loading' and name in ('time-pos', 'playlist-pos'):
            return
        if name == 'time-pos' and isinstance(data, (int, float)):
            self.tpos = float(data)
            self.broadcast()
        elif name == 'pause':
            if self.state in ('playing', 'paused'):
                self.state = 'paused' if data else 'playing'
                self.broadcast(force=True)
        elif name == 'playlist-pos' and isinstance(data, int) and data >= 0:
            if self.base + data != self.cur:
                self.tpos = 0.0     # 换到下一块；首块保留 loadfile 的起点偏移
            self.cur = self.base + data
            self.broadcast(force=True)
            asyncio.get_running_loop().create_task(self.feed())
        elif name == 'idle-active' and data is True and self.state == 'playing':
            asyncio.get_running_loop().create_task(self._ended(self.gen))
        elif name == 'speed' and isinstance(data, (int, float)):
            self.speed = float(data)
        elif name == 'mute':
            self.muted = bool(data)

    # ---- 视图
    def pos_ms(self):
        if not self.queue:
            return None
        c = self.queue[min(self.cur, len(self.queue) - 1)]
        return int(c['s'] + self.tpos * 1000)

    def view(self):
        cached = []
        if self.run:
            for c in self.run['_chunks_all']:
                ok = all(p['_c'].get('c') for p in c['parts']) if 'parts' in c else c.get('c')
                if ok and c['st'] not in ('textonly', 'broken', 'recording'):
                    if cached and c['s'] - cached[-1][1] <= SEAM_MS:
                        cached[-1][1] = c['e']
                    else:
                        cached.append([c['s'], c['e']])
        r = self.run
        return {
            'state': self.state, 'date': self.date, 'runKey': r['key'] if r else None,
            # lane = 'mix' 时两路混播；lanes / runKeys 列出正在播的各路与片段
            'lane': r['lane'] if r else None, 'lanes': list(r['lanes']) if r else [],
            'runKeys': list(r['runKeys']) if r else [], 'mix': bool(r and r['lane'] == 'mix'),
            'runS': r['s'] if r else None, 'runE': r['e'] if r else None,
            'title': r['title'] if r else '', 'posMs': self.pos_ms(), 'speed': self.speed,
            'muted': self.muted, 'continuous': self.continuous, 'cached': cached, 'error': self.error,
            'toast': self.toast, 'at': now_ms(),
        }

    def broadcast(self, force=False):
        t = time.monotonic()
        if not force and t - self.last_emit < 0.2:
            return
        self.last_emit = t
        self.b.emit('player', self.view())

    # ---- 播放逻辑
    # ---- 播放单位
    # 来源为“全部”时，按列表里的卡播：一张卡里有两路可播放的片段（同一时段两路都录到）就混播；
    # 只有一路时单路播放。选了单一来源（lanes）时只播那一路的片段。
    def _units(self, built, lanes, only_text, lane=None):
        by_key = {r['key']: r for r in built['runs']}
        out = []
        for it in built['items']:
            rs = [by_key[k] for k in it['runs'] if k in by_key]
            rs = [r for r in rs if r['playable'] and (not lanes or r['lane'] in lanes) and (not lane or r['lane'] == lane)
                  and (not only_text or r['n'] > 0)]
            if not rs:
                continue
            if not lanes and not lane and len({r['lane'] for r in rs}) > 1:
                rs.sort(key=lambda r: r['s'])
                out.append({'key': it['key'], 'lane': 'mix', 'lanes': sorted({r['lane'] for r in rs}),
                            's': min(r['s'] for r in rs), 'e': max(r['e'] for r in rs),
                            'title': next((r['title'] for r in rs if r['title']), ''), 'n': sum(r['n'] for r in rs),
                            'runs': rs, 'runKeys': [r['key'] for r in rs]})
            else:
                for r in rs:
                    out.append({'key': r['key'], 'lane': r['lane'], 'lanes': [r['lane']], 's': r['s'], 'e': r['e'],
                                'title': r['title'], 'n': r['n'], 'runs': [r], 'runKeys': [r['key']]})
        out.sort(key=lambda u: (u['s'], u['lane'] != 'mic', u['key']))
        return out

    def _pick_unit(self, built, ms, lane, lanes, only_text):
        units = self._units(built, lanes, only_text, lane)
        inside = [u for u in units if u['s'] <= ms < u['e']]
        if inside:
            return inside[0]
        after = [u for u in units if u['s'] >= ms]
        return min(after, key=lambda u: u['s']) if after else None

    def _unit_queue(self, built, u):
        """单位里按时间排好的全部块（含不可播的，用于画缓存条）和可播的队列。混播时队列是窗口。"""
        allc = []
        for r in u['runs']:
            allc += [c for c in built['_chunks'] if c['lane'] == r['lane'] and r['s'] <= c['s'] < r['e']]
        allc.sort(key=lambda c: (c['s'], c['lane']))
        playable = [c for c in allc if c['st'] not in ('textonly', 'broken', 'recording')]
        if built.get('source') != 'win':
            playable = [c for c in playable if c.get('c')] or playable
        if u['lane'] != 'mix':
            return allc, playable
        wins = plan_mix(playable, u['s'], u['e'])
        by_id = {c['id']: c for c in playable}
        for w in wins:
            for p in w['parts']:
                p['_c'] = by_id[p['id']]
        return wins, wins

    async def play(self, date, ms, lane=None, lanes=None, only_text=False, keep_pause=False, toast=None):
        if lane == 'mix':
            lane = None
        async with self.busy:
            self.gen += 1
            gen = self.gen
            built = self.b.days.get(date)
            if built is None:
                # 还没载入这天：先问 WIN（连不上时 load_day 会自己退回缓存）
                built = await self.b.load_day(date, refresh=True)
            u = self._pick_unit(built, ms, lane, lanes, only_text)
            self.lanes = lanes
            self.only_text = only_text
            self.error = None
            self.toast = toast
            if u is None:
                self.state = 'error'
                self.error = {'code': 'nothing', 'message': 'nothing playable here'}
                self.broadcast(force=True)
                return self.view()
            allc, queue = self._unit_queue(built, u)
            if not queue:
                self.state = 'error'
                self.error = {'code': 'nothing', 'message': 'nothing playable here'}
                self.broadcast(force=True)
                return self.view()
            self.date = date
            self.run = {k: v for k, v in u.items() if k != 'runs'}
            self.run['_chunks_all'] = allc
            self.queue = queue
            k = next((i for i, c in enumerate(queue) if c['s'] <= ms < c['e']), None)
            if k is None:
                k = next((i for i, c in enumerate(queue) if c['s'] >= ms), None)
            if built.get('source') != 'win' and (k is None or queue[k]['s'] - ms > CHUNK_MS):
                # 离线只看缓存：这一刻附近没有缓存的原声时直说，不要跳到几分钟后（或更早）的缓存去播
                self.state = 'error'
                self.error = {'code': 'nothing', 'message': 'not cached while offline'}
                self.broadcast(force=True)
                return self.view()
            k = k or 0
            off = max(0.0, (ms - queue[k]['s']) / 1000) if queue[k]['s'] <= ms else 0.0
            self.cur, self.base, self.loaded = k, k, 0
            self.state = 'loading'
            self.tpos = off
            self.broadcast(force=True)
            if self.writer:
                # 先停下旧的声音：取新原声 / 混音可能要一两秒，不该继续放旧的那段
                try:
                    await self.cmd('set_property', 'pause', True)
                except WinError:
                    pass
            got = await self.b.ensure_units(queue[k:k + 3])
            first = got.get(queue[k]['id'])
            if gen != self.gen:
                return self.view()
            if not isinstance(first, str):
                self.state = 'error'
                code = first.code if isinstance(first, WinError) else 'audio'
                self.error = {'code': code, 'message': getattr(first, 'message', code)}
                self.broadcast(force=True)
                return self.view()
            try:
                await self.ensure()
                await self.cmd('set_property', 'pause', True)
                await self.cmd('loadfile', first, 'replace', -1, f'start={off:.3f}')
                self.loaded = 1
                await self.cmd('set_property', 'speed', self.speed)
                for c in queue[k + 1:k + 3]:
                    p = got.get(c['id'])
                    if not isinstance(p, str):
                        break
                    await self.cmd('loadfile', p, 'append')
                    self.loaded += 1
                self.state = 'paused' if keep_pause else 'playing'
                await self.cmd('set_property', 'pause', bool(keep_pause))
            except WinError as e:
                self.state = 'error'
                self.error = {'code': e.code, 'message': e.message}
            self.broadcast(force=True)
            return self.view()

    async def feed(self):
        """当前块之后剩不到 2 块时，再取几块追加到 mpv 播放列表。"""
        if self.feeding or not self.queue:
            return
        self.feeding = True
        try:
            gen = self.gen
            nxt = self.base + self.loaded
            if nxt >= len(self.queue) or nxt - self.cur > 2:
                return
            batch = self.queue[nxt:nxt + 4]
            got = await self.b.ensure_units(batch)
            if gen != self.gen:
                return
            for c in batch:
                p = got.get(c['id'])
                if not isinstance(p, str):
                    break
                await self.cmd('loadfile', p, 'append-play')
                self.loaded += 1
        except WinError:
            pass
        finally:
            self.feeding = False

    async def _ended(self, gen):
        await asyncio.sleep(0.3)
        if gen != self.gen or self.state != 'playing':
            return
        if self.base + self.loaded < len(self.queue):
            # 还有块没送进去（网络慢）：从下一块接着播
            nxt = self.queue[self.base + self.loaded]
            await self.play(self.date, nxt['s'], self.run['lane'], self.lanes, self.only_text)
            return
        if self.continuous and self.run:
            built = self.b.days.get(self.date)
            if built:
                after = [u for u in self._units(built, self.lanes, self.only_text)
                         if u['s'] >= self.run['e'] - SEAM_MS and u['key'] != self.run['key']]
                if after:
                    nu = min(after, key=lambda u: u['s'])
                    gap = max(0, nu['s'] - self.run['e'])
                    toast = {'kind': 'gap', 'ms': gap, 'to': nu['s'], 'at': now_ms()} if gap > MERGE_MS else None
                    await self.play(self.date, nu['s'], nu['lane'] if nu['lane'] != 'mix' else None, self.lanes,
                                    self.only_text, toast=toast)
                    return
        self.state = 'ended'
        if self.queue:
            self.cur = len(self.queue) - 1
            self.tpos = (self.queue[-1]['e'] - self.queue[-1]['s']) / 1000
        self.broadcast(force=True)

    async def set_pause(self, on):
        if self.state == 'ended' and not on and self.run:
            return await self.play(self.date, self.run['s'], self.run['lane'], self.lanes, self.only_text)
        if self.state not in ('playing', 'paused'):
            return self.view()
        await self.cmd('set_property', 'pause', bool(on))
        self.state = 'paused' if on else 'playing'
        self.broadcast(force=True)
        return self.view()

    async def toggle(self):
        return await self.set_pause(self.state == 'playing')

    async def seek(self, ms):
        if not self.run:
            return self.view()
        ms = max(self.run['s'], min(ms, self.run['e'] - 200))
        c = self.queue[self.cur] if self.queue and self.cur < len(self.queue) else None
        if c and c['s'] <= ms < c['e'] and self.state in ('playing', 'paused'):
            await self.cmd('seek', (ms - c['s']) / 1000, 'absolute')
            self.tpos = (ms - c['s']) / 1000
            self.broadcast(force=True)
            return self.view()
        return await self.play(self.date, ms, self.run['lane'], self.lanes, self.only_text,
                               keep_pause=self.state == 'paused')

    async def seek_rel(self, delta):
        p = self.pos_ms()
        if p is None:
            return self.view()
        return await self.seek(p + delta)

    async def jump_run(self, direction):
        """[ ] 上一段 / 下一段：按播放单位走（来源为全部时就是列表里的卡）。"""
        built = self.b.days.get(self.date) if self.date else None
        if not built or not self.run:
            return self.view()
        units = self._units(built, self.lanes, self.only_text)
        i = next((j for j, u in enumerate(units) if u['key'] == self.run['key']), None)
        if i is None:
            cand = [u for u in units if (u['s'] > self.run['s'] if direction > 0 else u['s'] < self.run['s'])]
            nu = (cand[0] if direction > 0 else cand[-1]) if cand else None
        else:
            j = i + (1 if direction > 0 else -1)
            nu = units[j] if 0 <= j < len(units) else None
        if nu is None:
            return self.view()
        return await self.play(self.date, nu['s'], nu['lane'] if nu['lane'] != 'mix' else None, self.lanes,
                               self.only_text)

    async def set_speed(self, rate):
        rate = min(SPEEDS, key=lambda s: abs(s - rate))
        self.speed = rate
        if self.writer:
            await self.cmd('set_property', 'speed', rate)
        self.broadcast(force=True)
        return self.view()

    async def set_mute(self, on):
        self.muted = on
        if self.writer:
            await self.cmd('set_property', 'mute', on)
        self.broadcast(force=True)
        return self.view()

    async def stop(self):
        self.gen += 1
        if self.writer:
            try:
                await self.cmd('stop')
            except WinError:
                pass
        self.state, self.run, self.queue, self.error = 'idle', None, [], None
        self.broadcast(force=True)
        return self.view()

    async def shutdown(self):
        if self.writer:
            try:
                await self.cmd('quit')
            except Exception:
                pass
        if self.proc and self.proc.returncode is None:
            try:
                self.proc.terminate()
            except ProcessLookupError:
                pass


# ---------------------------------------------------------------- 服务

async def serve(cfg, backend):
    cfg.ensure_dirs()
    if os.path.exists(cfg.sock):
        try:
            r, w = await asyncio.open_unix_connection(cfg.sock)
            w.close()
            log('already running')
            return 0
        except OSError:
            os.unlink(cfg.sock)
    bridge = Bridge(cfg, backend)
    stop = asyncio.Event()

    async def handle(reader, writer):
        bridge.clients.add(writer)
        try:
            while True:
                line = await reader.readline()
                if not line:
                    break
                if len(line) > 65536:
                    continue
                try:
                    msg = json.loads(line)
                except ValueError:
                    continue
                rid = msg.get('id')

                async def run(msg=msg, rid=rid):
                    try:
                        data = await bridge.dispatch(msg.get('cmd'), msg.get('args') or {})
                        res = {'id': rid, 'ok': True, 'data': redact(data) if cfg.redact else data}
                    except (WinError, ValueError) as e:
                        res = {'id': rid, 'ok': False, 'error': {'code': getattr(e, 'code', 'bad'), 'message': str(e)[:200]}}
                    except Exception as e:  # 不把异常内容（可能含数据）外泄，只给类型
                        log('error', type(e).__name__)
                        res = {'id': rid, 'ok': False, 'error': {'code': 'internal', 'message': type(e).__name__}}
                    try:
                        writer.write((json.dumps(res, ensure_ascii=False) + '\n').encode())
                        await writer.drain()
                    except Exception:
                        pass
                asyncio.get_running_loop().create_task(run())
                if msg.get('cmd') == 'quit':
                    stop.set()
        finally:
            bridge.clients.discard(writer)
            try:
                writer.close()
            except Exception:
                pass

    old = os.umask(0o177)
    server = await asyncio.start_unix_server(handle, path=cfg.sock)
    os.umask(old)
    os.chmod(cfg.sock, 0o600)
    loop = asyncio.get_running_loop()
    for s in (signal.SIGTERM, signal.SIGINT):
        loop.add_signal_handler(s, stop.set)

    async def idle_watch():
        while not stop.is_set():
            await asyncio.sleep(30)
            if (not bridge.clients and bridge.player.state not in ('playing', 'loading')
                    and time.monotonic() - bridge.last_activity > cfg.idle_exit):
                stop.set()
    loop.create_task(idle_watch())
    bridge.cmd_quit = lambda a: asyncio.sleep(0, {'bye': True})
    log('serving', 'demo=' + (cfg.demo or 'no'))
    await stop.wait()
    server.close()
    await bridge.player.shutdown()
    try:
        os.unlink(cfg.sock)
    except OSError:
        pass
    return 0


# ---------------------------------------------------------------- 命令行（测试与验收用；不打印转写内容）

def fmt_ms(ms):
    return dt.datetime.fromtimestamp(ms / 1000).astimezone().strftime('%H:%M:%S') if ms else '--'


def make_backend(cfg):
    if cfg.demo:
        sys.path.insert(0, HERE)
        import reeng_demo
        return reeng_demo.DemoBackend(cfg)
    return WinBackend(cfg)


async def cli(argv):
    import argparse
    ap = argparse.ArgumentParser(prog='reeng-bridge')
    ap.add_argument('--demo', metavar='SCENARIO', default=env('REENG_DEMO', None) or None,
                    help='使用虚构演示数据：normal|offline|txerror|audioerror|slow|stalled')
    sub = ap.add_subparsers(dest='cmd', required=True)
    sub.add_parser('serve')
    sub.add_parser('status')
    p = sub.add_parser('day')
    p.add_argument('date')
    p.add_argument('--cache-only', action='store_true')
    p.add_argument('--spans', action='store_true', help='逐段列出块状态（只有时间，没有文字）')
    p = sub.add_parser('days')
    p.add_argument('frm')
    p.add_argument('to')
    p = sub.add_parser('search')
    p.add_argument('q')
    p.add_argument('frm')
    p.add_argument('to')
    p = sub.add_parser('fetch-test', help='取一个音频块并核对可解码，只打印时长与格式')
    p.add_argument('date')
    p = sub.add_parser('mix-test', help='找一段两路同时段的录音，静音混播；只打印时间、电平和播放状态')
    p.add_argument('date')
    p = sub.add_parser('play-test', help='用静音输出播放一小段，只打印播放状态')
    p.add_argument('date')
    p.add_argument('--speed', type=float, default=1.5)
    sub.add_parser('warm', help='演示模式：把演示数据预先写进缓存（离线场景用）')
    a = ap.parse_args(argv)
    cfg = Config(a.demo)
    cfg.ensure_dirs()
    backend = make_backend(cfg)
    if a.cmd == 'serve':
        return await serve(cfg, backend)
    b = Bridge(cfg, backend)
    if a.cmd == 'status':
        st = await b.cmd_status({})
        print(json.dumps({k: st[k] for k in ('win', 'code', 'message', 'stalledMin')}, ensure_ascii=False))
        print('lastAudio', fmt_ms(st.get('lastAudio')))
    elif a.cmd == 'day':
        d = await b.cmd_day({'date': a.date, 'cacheOnly': a.cache_only})
        s = d['stats']
        print(f"date {d['date']} source {d['source']} txOk {d['txOk']} txError {(d['txError'] or {}).get('code')} "
              f"error {(d['error'] or {}).get('code')}")
        print(f"runs {s['runs']} items {s['items']} withText {s['withText']} noText {s['noText']} "
              f"lines {s['lines']} recorded {s['recMs'] // 60000} min")
        st = {}
        for r in d['runs']:
            for sp in r['spans']:
                st[sp['st']] = st.get(sp['st'], 0) + (sp['e'] - sp['s']) // CHUNK_MS
        print('chunk states', json.dumps(st))
        print('items', len(d['items']), 'two-lane items', sum(1 for it in d['items'] if len(it['lanes']) > 1))
        for r in d['runs'][:12]:
            print(f"  {r['lane']} {fmt_ms(r['s'])}–{fmt_ms(r['e'])} chunks {r['chunks']} lines {r['n']} notext {r['notext']} "
                  f"notches {len(r['notches'])} playable {r['playable']}")
        if len(d['runs']) > 12:
            print(f"  … {len(d['runs']) - 12} more")
        if a.spans:
            for r in d['runs']:
                for sp in r['spans']:
                    print(f"  span {r['lane']} {sp['st']} {fmt_ms(sp['s'])}–{fmt_ms(sp['e'])}")
            for it in d['items']:
                print(f"  item {fmt_ms(it['s'])}–{fmt_ms(it['e'])} lanes {'+'.join(it['lanes'])} runs {len(it['runs'])} lines {it['n']}")
    elif a.cmd == 'days':
        d = await b.cmd_days({'from': a.frm, 'to': a.to})
        print('source', d['source'])
        for k, v in sorted(d['days'].items()):
            print(f"  {k} {v['sec'] // 60} min mic {v['mic']} sys {v['sys']}")
    elif a.cmd == 'search':
        r = await b.cmd_search({'q': a.q, 'from': a.frm, 'to': a.to})
        print('total', r['total'], 'remote', r['remote'], 'days', [(g['date'], len(g['hits'])) for g in r['groups']])
    elif a.cmd == 'fetch-test':
        built = await b.load_day(a.date)
        c = next((c for c in reversed(built['_chunks']) if c['st'] in ('ok', 'notext') and c['size'] >= MIN_PLAYABLE), None)
        if not c:
            print('no playable chunk')
            return 1
        t = time.monotonic()
        got = await b.ensure_audio([c])
        p = got[c['id']]
        if not isinstance(p, str):
            print('fetch failed', getattr(p, 'code', p))
            return 1
        import subprocess
        pr = subprocess.run(['ffprobe', '-v', 'error', '-show_entries', 'format=duration:stream=codec_name,sample_rate,channels',
                             '-of', 'compact', p], capture_output=True, text=True)
        print('chunk', fmt_ms(c['s']), c['lane'], 'state', c['st'], 'bytes', os.path.getsize(p), 'fetch',
              f'{time.monotonic() - t:.2f}s', 'probe', pr.stdout.strip().replace('\n', ' | '))
    elif a.cmd == 'play-test':
        cfg.ao = 'null'
        built = await b.load_day(a.date)
        r = max(built['runs'], key=lambda r: (r['playable'], r['chunks']), default=None)
        if not r or not r['playable']:
            print('no playable run')
            return 1
        target = r['s'] + min(45_000, (r['e'] - r['s']) // 2)
        v = await b.player.play(a.date, target, r['lane'])
        print('play', v['state'], 'run', fmt_ms(r['s']), '→', fmt_ms(r['e']), 'target', fmt_ms(target), 'pos', fmt_ms(v['posMs']))
        await b.player.set_speed(a.speed)
        await asyncio.sleep(1.0)
        p0 = b.player.pos_ms()
        await asyncio.sleep(4)
        p1 = b.player.pos_ms()
        print('speed', b.player.speed, 'advanced', f'{(p1 - p0) / 1000:.2f}s in 4s wall', 'state', b.player.state)
        await b.player.seek(target + 40_000)
        await asyncio.sleep(1.5)
        print('seek +40s → pos', fmt_ms(b.player.pos_ms()), 'chunk', b.player.cur - b.player.base, 'state', b.player.state)
        await b.player.set_pause(True)
        q0 = b.player.pos_ms()
        await asyncio.sleep(1.5)
        print('paused moved', (b.player.pos_ms() - q0), 'ms', 'state', b.player.state)
        await b.player.shutdown()
    elif a.cmd == 'mix-test':
        cfg.ao = 'null'
        built = await b.load_day(a.date)
        units = b.player._units(built, None, False)
        mixes = [u for u in units if u['lane'] == 'mix']
        print('units', len(units), 'mixed', len(mixes), 'single', len(units) - len(mixes))
        if not mixes:
            print('no two-lane item on', a.date)
            return 1
        u = mixes[0]
        wins, _ = b.player._unit_queue(built, u)
        both = [w for w in wins if len(w['lanes']) > 1]
        print('item', fmt_ms(u['s']), '->', fmt_ms(u['e']), 'lanes', u['lanes'], 'windows', len(wins), 'two-lane', len(both))
        w = both[0] if both else wins[0]
        target = w['s'] + 1000
        t0 = time.monotonic()
        v = await b.player.play(a.date, target)
        print('play', v['state'], 'lane', v['lane'], 'lanes', v['lanes'], 'mix', v['mix'], 'pos', fmt_ms(v['posMs']),
              f'start {time.monotonic() - t0:.2f}s')
        import subprocess

        def mean_db(path, off=0.0, dur=None):
            cmd = ['ffmpeg', '-v', 'info', '-nostdin', '-ss', f'{off:.3f}'] + (['-t', f'{dur:.3f}'] if dur else []) + [
                '-i', path, '-af', 'volumedetect', '-f', 'null', '-']
            r = subprocess.run(cmd, capture_output=True, text=True)
            m = re.search(r'mean_volume: (-?[0-9.]+) dB', r.stderr)
            return float(m.group(1)) if m else None
        mp = b.store.mix_path(w['id'])
        if os.path.exists(mp):
            pr = subprocess.run(['ffprobe', '-v', 'error', '-show_entries', 'format=duration:stream=codec_name,sample_rate,channels',
                                 '-of', 'compact', mp], capture_output=True, text=True)
            print('window', fmt_ms(w['s']), '->', fmt_ms(w['e']), 'mixed file', pr.stdout.strip().replace('\n', ' | '))
            for part in w['parts']:
                src = b.store.audio_path(part['id'])
                print(f"  part {part['lane']} at +{part['at'] / 1000:.1f}s for {part['dur'] / 1000:.1f}s: "
                      f"source {mean_db(src, part['off'] / 1000, part['dur'] / 1000)} dB, "
                      f"mix same span {mean_db(mp, part['at'] / 1000, part['dur'] / 1000)} dB")
        await asyncio.sleep(1.0)
        p0 = b.player.pos_ms()
        await asyncio.sleep(3)
        print('advanced', f'{(b.player.pos_ms() - p0) / 1000:.2f}s in 3s wall', 'state', b.player.state)
        await b.player.shutdown()
    elif a.cmd == 'warm':
        for d in backend.demo_dates():
            await b.load_day(d)
        # 演示“离线只播已缓存”：预先缓存昨天 14:31–14:34 的几块原声
        y = backend.demo_dates()[-2]
        lo, hi = backend._ms(1, '14:31'), backend._ms(1, '14:34')
        await b.ensure_audio([c for c in b.days[y]['_chunks'] if c['lane'] == 'mic' and lo <= c['s'] < hi])
        await b.cmd_days({'from': backend.demo_dates()[0], 'to': backend.demo_dates()[-1]})
        print('warmed', len(backend.demo_dates()), 'days into', cfg.cache_dir)
    return 0


def main():
    try:
        return asyncio.run(cli(sys.argv[1:]))
    except KeyboardInterrupt:
        return 130


if __name__ == '__main__':
    sys.exit(main())
