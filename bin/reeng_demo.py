"""虚构演示数据（与 design/ 线稿同一套语料），给预览、截图和状态测试用。

不连 WIN、不读任何真实录音。音频是用 ffmpeg 合成的音调与噪声。
场景（REENG_DEMO / --demo）：
  normal      正常
  offline     WIN 离线（先用 warm 把演示数据写进缓存，才能看到“只看缓存”）
  txerror     能连上 WIN，但转写服务认证失败
  audioerror  原声取不到
  slow        每次请求慢 2.5 秒（看加载骨架）
  stalled     WIN 在线但 25 分钟没有新录音（今天视图）
"""
import asyncio
import datetime as dt
import os
import random
import subprocess
import time

from reeng_bridge import CHUNK_MS, WinError

POOL = {
    'memo': ['今天先把季度路线图草稿过一遍。', '路上想到，图标可以再简单些。', '下午记得回一下设计那边的消息。', '这周五之前要把演示版本准备好。'],
    'meeting': ['先过一下第三页的时间点。', '这个里程碑能不能往后挪一周？', '我觉得风险主要在接口联调。', '那就先这么定，周三再对一次。',
                '测试环境下周一能准备好吗？', '文档我来补，今天下班前发群里。'],
    'design': ['图标的回绕箭头再收一点。', '竖条三根就够了，不要更多。', '深色主题下线条要再细一点。', '这个空档的斜纹会不会太花？'],
    'podcast': ['这一期我们从城东一路骑到河边。', '路上风很大，但是景色特别好。', '下一站我们去老城区的早市。', '记得戴好头盔，注意安全。'],
    'news': ['今天早间的几条消息。', '本市明天有小雨，气温回落。', '地铁新线路下月开通试运营。'],
    'course': ['这一节讲锚点布局。', '先看父元素的尺寸怎么传下来。', '最后留一个小练习。'],
    'reading': ['今天读到第六章。', '作者这里的比喻挺有意思。', '明天争取读完这一部分。'],
    'movie': ['（音乐）', '你确定要这么做吗？', '（音乐）'],
    'standup': ['昨天把列表页做完了。', '今天继续做播放条。', '没有阻塞。'],
    'call_mic': ['嗯，我记一下。', '这个价格还能再谈吗？', '那安装大概要多久？', '好的，明白了。'],
    'call_sys': ['对，我们这边可以安排。', '大概两三个小时就能装好。', '这个我回头再跟您确认。', '没问题。'],
}

CALL = [
    ('14:10:12', 'mic', '我', '喂，您好，我想确认一下上周发来的报价单。'),
    ('14:10:20', 'sys', '说话人 2', '好的，您说的是分三档的那一份吧？'),
    ('14:10:31', 'mic', '我', '对，第二档的安装费是不是已经含税了？'),
    ('14:10:39', 'sys', '说话人 2', '含税的，运输费另算。'),
    ('14:11:02', 'mic', '我', '明白。那如果周五前确认，交付能排到下周三吗？'),
    ('14:11:15', 'sys', '说话人 2', '可以的，我这边先记下。'),
    ('14:11:40', 'mic', '我', '好，颜色样板也麻烦一起准备。'),
    ('14:31:02', 'sys', '说话人 2', '运输那边我再确认一次，大概两百左右。'),
    ('14:31:18', 'mic', '我', '好的。安装是周三上午还是下午？'),
    ('14:31:40', 'sys', '说话人 2', '交付时间我这边先按下周三下午排。'),
    ('14:32:08', 'mic', '我', '那就按第二档来，报价单麻烦周五前发我邮箱。'),
    ('14:32:15', 'sys', '说话人 2', '没问题，我下午先把修改版发过去。'),
    ('14:32:30', 'mic', '我', '好，收到后我再确认一下颜色。'),
    ('14:32:51', 'sys', '说话人 2', '颜色样板也一起寄，周四能到。'),
    ('14:33:20', 'mic', '我', '行，那先这样，辛苦了。'),
    ('14:46:50', 'sys', '说话人 2', '报价单修改版下午四点前发出。'),
]

# 天偏移 → [(lane, start, end, pool, speaker, has_text, extra)]
PLAN = {
    0: [('mic', '08:40', '08:47', 'memo', '我', True, None), ('sys', '09:02', '09:20', 'news', '播报', True, None),
        ('mic', '09:31', '09:33', None, '', False, None), ('mic', '10:02', '10:31', 'standup', '我', True, None),
        ('mic', '10:38', '10:41', None, '', False, 'pending')],
    1: [('mic', '08:52', '09:05', 'memo', '我', True, None), ('sys', '09:10', '09:48', 'course', '说话人 4', True, None),
        ('mic', '10:00', '11:24', 'meeting', '说话人 3', True, None), ('mic', '12:30', '12:33', 'memo', '我', True, 'textonly'),
        ('mic', '13:05', '13:41', 'design', '我', True, None), ('mic', '14:10', '14:47', None, '我', True, 'call'),
        ('sys', '14:10', '14:47', None, '说话人 2', True, 'call'), ('sys', '15:00', '15:52', 'podcast', '说话人 2', True, None),
        ('mic', '15:58', '16:01', None, '', False, None), ('mic', '19:30', '20:05', 'reading', '我', True, None),
        ('sys', '21:00', '22:10', 'movie', '说话人 5', True, 'sparse')],
    2: [('mic', '09:30', '10:33', 'meeting', '说话人 3', True, None), ('mic', '14:00', '15:03', 'design', '我', True, None)],
    3: [('mic', '10:00', '12:10', 'meeting', '说话人 3', True, None), ('mic', '16:00', '17:30', 'memo', '我', True, 'q1124'),
        ('sys', '20:00', '21:30', 'podcast', '说话人 2', True, None)],
    4: [],
    5: [('mic', '20:00', '20:45', 'reading', '我', True, None)],
    6: [('mic', '09:00', '10:00', 'meeting', '说话人 3', True, None), ('mic', '13:00', '13:58', 'design', '我', True, None)],
}
SPECIAL = {
    (0, '08:44:10'): ('mic', '我', '上午先把昨天的报价对比表整理出来。'),
    (1, '10:14:05'): ('mic', '说话人 3', '竞品的报价策略这页下次再细看。'),
    (3, '16:20:31'): ('mic', '我', '报价先别对外，等内部评审完。'),
}


class DemoBackend:
    def __init__(self, cfg):
        self.cfg = cfg
        self.scenario = cfg.demo or 'normal'
        self.today = dt.date.today()
        base = dt.datetime.combine(self.today, dt.time(10, 42)).astimezone()
        self.now0 = int(base.timestamp() * 1000)
        self.t0 = time.monotonic()
        self.src = os.path.join(cfg.cache_dir, 'demo-src')
        os.makedirs(self.src, mode=0o700, exist_ok=True)
        self.files, self.lines = self._generate()

    def now(self):
        return int(self.now0 + (time.monotonic() - self.t0) * 1000)

    def demo_dates(self):
        return [(self.today - dt.timedelta(days=i)).isoformat() for i in range(6, -1, -1)]

    def _ms(self, day, hhmm):
        p = [int(x) for x in hhmm.split(':')] + [0]
        d = self.today - dt.timedelta(days=day)
        return int(dt.datetime(d.year, d.month, d.day, p[0], p[1], p[2]).astimezone().timestamp() * 1000)

    @staticmethod
    def _name(lane, ts):
        u = dt.datetime.fromtimestamp(ts / 1000, dt.timezone.utc).strftime('%Y-%m-%d_%H-%M-%S')
        return f"{'Demo Mic (input)' if lane == 'mic' else 'Demo Speakers (output)'}_{u}.mp4"

    def _generate(self):
        rnd = random.Random(20261126)
        files, lines = [], []
        for day, runs in PLAN.items():
            for lane, a, b, pool, spk, has_text, extra in runs:
                s, e = self._ms(day, a), self._ms(day, b)
                chunks = []
                t = s
                while t < e:
                    skip = extra == 'call' and lane == 'mic' and day == 1 and self._ms(1, '14:20') <= t < self._ms(1, '14:20') + CHUNK_MS
                    if not skip:
                        chunks.append(t)
                    t += CHUNK_MS
                if extra != 'textonly':
                    for ts in chunks:
                        size = 240_000 if has_text else 180_000
                        if extra == 'pending' and ts == chunks[-1]:
                            size = 44
                        files.append({'n': self._name(lane, ts), 'io': 'output' if lane == 'sys' else 'input', 'ts': ts,
                                      'size': size, 'mt': ts + CHUNK_MS,
                                      'kind': pool or ('call' if extra == 'call' else 'quiet')})
                if not has_text:
                    continue
                if extra == 'call':
                    pool = 'call_' + lane
                    busy = [self._ms(1, h) for h, *_ in CALL]
                step = (18, 40) if extra == 'sparse' else (9, 22)
                t = s + rnd.randint(2, 8) * 1000
                while t < e - 2000:
                    ts = max(c for c in chunks if c <= t) if any(c <= t for c in chunks) else s
                    near = extra == 'call' and any(abs(t - x) < 25_000 for x in busy)
                    if ts + CHUNK_MS > t and not near:
                        sp = spk if pool != 'meeting' else rnd.choice(['我', spk])
                        lines.append({'f': self._name(lane, ts), 'ts': ts, 's': (t - ts) / 1000, 'e': (t - ts) / 1000 + 3.2,
                                      't': rnd.choice(POOL[pool]), 'io': 'output' if lane == 'sys' else 'input', 'sp': sp})
                    t += rnd.randint(*step) * 1000
            for (dday, hms), (lane, sp, text) in SPECIAL.items():
                if dday == day:
                    t = self._ms(day, hms)
                    ts = t - ((t // 1000) % 30) * 1000
                    lines.append({'f': self._name(lane, ts), 'ts': ts, 's': (t - ts) / 1000, 'e': (t - ts) / 1000 + 3,
                                  't': text, 'io': 'input', 'sp': sp})
        call0 = self._ms(1, '14:10')
        for hms, lane, sp, text in CALL:
            t = self._ms(1, hms)
            ts = call0 + ((t - call0) // CHUNK_MS) * CHUNK_MS
            lines.append({'f': self._name(lane, ts), 'ts': ts, 's': (t - ts) / 1000, 'e': (t - ts) / 1000 + 3,
                          't': text, 'io': 'output' if lane == 'sys' else 'input', 'sp': sp})
        # 片段 10:38 的最后几块还在转写中：去掉它们的文字（本来就没有）
        return files, lines

    async def _delay(self):
        await asyncio.sleep(2.5 if self.scenario == 'slow' else 0.15)
        if self.scenario == 'offline':
            raise WinError('offline', 'ssh: connect to host timed out')

    def _health(self):
        last = max(f['ts'] for f in self.files if f['ts'] <= self.now())
        if self.scenario == 'stalled':
            last = self.now() - 25 * 60_000
        return {'status': 'healthy', 'audio': 'ok', 'lastAudio': last + CHUNK_MS, 'version': 'demo'}

    async def call(self, req, timeout=30):
        await self._delay()
        op = req.get('op')
        now = self.now()
        if op == 'health':
            return self._health()
        if op in ('list', 'day'):
            a, b = int(req['from']), int(req['to'])
            fs = [f for f in self.files if a <= f['ts'] < b and f['ts'] <= now]
            if self.scenario == 'stalled':
                fs = [f for f in fs if f['ts'] <= now - 25 * 60_000]
            if req.get('tsOnly'):
                return {'files': [[f['ts'], 1 if f['io'] == 'output' else 0] for f in fs], 'pending': [], 'now': now}
            out = {'files': [{k: f[k] for k in ('n', 'io', 'ts', 'size', 'mt')} for f in fs], 'pending': [], 'now': now}
            if op == 'day':
                if self.scenario == 'txerror':
                    out['lines'] = None
                    out['txErr'] = {'code': 'auth', 'message': 'screenpipe api 403'}
                else:
                    out['lines'] = [dict(l) for l in self.lines if a <= l['ts'] < b and l['ts'] <= now]
                    out['txErr'] = None
                out['health'] = self._health()
            return out
        if op == 'search':
            if self.scenario == 'txerror':
                raise WinError('auth', 'screenpipe api 403')
            q = str(req.get('q') or '').casefold()
            a, b = int(req['from']), int(req['to'])
            return {'lines': [dict(l) for l in self.lines if a <= l['ts'] < b and q in l['t'].casefold()]}
        raise WinError('bad', 'unknown op')

    def _synth(self, f):
        path = os.path.join(self.src, f['kind'] + '-' + f['n'].replace(' ', '_'))
        if os.path.exists(path):
            return path
        # 麦克风 220 Hz（含 330 泛音），系统声 330 Hz（含 495 泛音）：混播测试按 220 / 495 区分两路
        freq = {'quiet': 0}.get(f['kind'], 330 if f['io'] == 'output' else 220)
        if freq:
            expr = f"0.22*sin(2*PI*{freq}*t)*(0.55+0.45*sin(2*PI*2.7*t))+0.15*sin(2*PI*{freq * 1.5}*t)*(0.5+0.5*sin(2*PI*0.9*t))"
            src = ['-f', 'lavfi', '-i', f'aevalsrc={expr}:s=16000:d=30']
        else:
            src = ['-f', 'lavfi', '-i', 'anoisesrc=color=pink:amplitude=0.03:sample_rate=16000:duration=30']
        subprocess.run(['ffmpeg', '-v', 'error', '-y', *src, '-ac', '1', '-c:a', 'aac', '-b:a', '32k', path],
                       check=True, timeout=30)
        return path

    async def fetch(self, names, timeout=60):
        await self._delay()
        by = {f['n']: f for f in self.files}
        out = {}
        for n in names:
            f = by.get(n)
            if self.scenario == 'audioerror' or f is None:
                out[n] = WinError('audio-missing')
                continue
            if f['size'] < 2048:
                out[n] = WinError('audio-bad-file')
                continue
            path = await asyncio.get_running_loop().run_in_executor(None, self._synth, f)
            with open(path, 'rb') as fh:
                out[n] = fh.read()
        return out
