// reeng_win.js — 在 WIN 上由 node 执行，经 SSH 标准输入送达（远端命令固定为 `node -`）。
//
// 只读，三件事：
//   1. 列出 Screenpipe 录音目录里的音频块（文件名 + 大小 + 时间）；
//   2. 经本机 127.0.0.1 的 Screenpipe API 取转写；
//   3. 按白名单读取音频块字节，路径严格限制在录音目录内。
//
// 令牌在本进程内由官方 CLI（设置 SCREENPIPE_DATA_DIR）取得，只用于本机回环请求，
// 从不写到标准输出、标准错误或任何文件。
// 请求由 Alma 端以 JSON 字面量替换下面 REQ 的占位注释（json.dumps，ASCII 转义）。
'use strict';
const REQ = /*@@REQ@@*/null;

const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

// 路径由 Alma 端的本机配置传来（REENG_WIN_DATA_DIR / REENG_WIN_EXE）；没配时用 Screenpipe 的默认位置
const CONF = REQ.conf || {};
const DATA_DIR = String(CONF.dataDir || path.join(os.homedir(), '.screenpipe'));
const EXE = String(CONF.exe || 'screenpipe');
const API = 'http://127.0.0.1:' + (Number(CONF.port) > 0 ? Number(CONF.port) : 3030);
const NAME_RE = /^([^\\/:*?"<>|]{1,200}) \((input|output)\)_(\d{4})-(\d{2})-(\d{2})_(\d{2})-(\d{2})-(\d{2})\.mp4$/;
const MAX_TEXT = 2000;
const MAX_FILE = 50 * 1024 * 1024;

function out(obj) { process.stdout.write(JSON.stringify(obj) + '\n'); }
function audioDir() { return path.join(DATA_DIR, 'data'); }
function num(v) { const n = Number(v); return Number.isFinite(n) ? n : null; }
function iso(ms) { return new Date(ms).toISOString(); }
function fail(code, message) { const e = new Error(message); e.code = code; return e; }
function errInfo(e) {
  const code = e && typeof e.code === 'string' ? e.code : 'win';
  return { code, message: String((e && e.message) || e).slice(0, 200) };
}

function parseName(n) {
  const m = NAME_RE.exec(n);
  if (!m) return null;
  return { dev: m[1], io: m[2], ts: Date.UTC(+m[3], +m[4] - 1, +m[5], +m[6], +m[7], +m[8]) };
}

function list(fromMs, toMs, tsOnly) {
  const dir = audioDir();
  let names;
  try { names = fs.readdirSync(dir); } catch (e) { throw fail('fs', 'cannot read recording dir'); }
  const files = [];
  for (const n of names) {
    const p = parseName(n);
    if (!p || p.ts < fromMs || p.ts >= toMs) continue;
    if (tsOnly) { files.push([p.ts, p.io === 'output' ? 1 : 0]); continue; }
    let st;
    try { st = fs.statSync(path.join(dir, n)); } catch (e) { continue; }
    if (!st.isFile()) continue;
    files.push({ n, dev: p.dev, io: p.io, ts: p.ts, size: st.size, mt: Math.round(st.mtimeMs) });
  }
  let pending = [];
  try { pending = fs.readdirSync(path.join(dir, 'pending-transcriptions')).filter(x => NAME_RE.test(x)); } catch (e) { /* 没有就算了 */ }
  return { files, pending, now: Date.now() };
}

let TOKEN = null;
function token() {
  if (TOKEN !== null) return TOKEN;
  const r = spawnSync(EXE, ['auth', 'token'], {
    env: Object.assign({}, process.env, { SCREENPIPE_DATA_DIR: DATA_DIR }),
    encoding: 'utf8', timeout: 15000, windowsHide: true,
  });
  const t = String(r.stdout || '').trim().split(/\r?\n/).pop() || '';
  if (r.status !== 0 || !t) throw fail('auth', 'screenpipe auth token failed');
  TOKEN = t;
  return TOKEN;
}

async function api(p, auth) {
  let r;
  try {
    r = await fetch(API + p, {
      headers: auth ? { Authorization: 'Bearer ' + token() } : {},
      signal: AbortSignal.timeout(15000),
    });
  } catch (e) {
    if (e && e.code === 'auth') throw e;
    throw fail('apidown', 'screenpipe api unreachable');
  }
  if (r.status === 401 || r.status === 403) throw fail('auth', 'screenpipe api ' + r.status);
  if (r.status !== 200) throw fail('api', 'screenpipe api ' + r.status);
  return r.json();
}

function speakerOf(c) {
  const s = c.speaker;
  if (s && typeof s === 'object' && typeof s.name === 'string' && s.name.trim()) return s.name.trim().slice(0, 60);
  if (typeof c.speaker_label === 'string' && c.speaker_label.trim()) return c.speaker_label.trim().slice(0, 60);
  return '';
}

async function transcripts(fromMs, toMs, q) {
  const lines = [];
  let offset = 0;
  const limit = 5000;
  for (let page = 0; page < 20; page++) {
    let qs = 'content_type=audio&limit=' + limit + '&offset=' + offset
      + '&start_time=' + encodeURIComponent(iso(fromMs)) + '&end_time=' + encodeURIComponent(iso(toMs));
    if (q) qs += '&q=' + encodeURIComponent(q);
    const j = await api('/search?' + qs, true);
    const data = Array.isArray(j.data) ? j.data : [];
    for (const it of data) {
      if (!it || it.type !== 'Audio') continue;
      const c = it.content || {};
      lines.push({
        f: String(c.file_path || '').split(/[\\/]/).pop(),
        ts: Date.parse(c.timestamp),
        s: num(c.start_time),
        e: num(c.end_time),
        t: String(c.transcription || c.text || '').slice(0, MAX_TEXT),
        io: c.device_type === 'Output' ? 'output' : 'input',
        sp: speakerOf(c),
      });
    }
    offset += data.length;
    const total = (j.pagination && Number(j.pagination.total)) || 0;
    if (data.length === 0 || offset >= total) break;
  }
  return lines;
}

async function health() {
  const j = await api('/health', false);
  return {
    status: String(j.status || ''),
    audio: String(j.audio_status || ''),
    lastAudio: j.last_audio_timestamp ? Date.parse(j.last_audio_timestamp) : null,
    version: String(j.version || ''),
  };
}

function fetchFiles(names) {
  let dir;
  try { dir = fs.realpathSync(audioDir()); } catch (e) { out({ ok: false, error: { code: 'fs', message: 'no recording dir' } }); return; }
  const header = o => process.stdout.write('@@FILE ' + JSON.stringify(o) + '\n');
  for (const n of Array.isArray(names) ? names.slice(0, 40) : []) {
    if (typeof n !== 'string' || !NAME_RE.test(n) || n.indexOf('..') !== -1) { header({ n: String(n).slice(0, 80), err: 'bad-name', size: 0 }); continue; }
    let rp;
    try { rp = fs.realpathSync(path.join(dir, n)); } catch (e) { header({ n, err: 'missing', size: 0 }); continue; }
    if (path.dirname(rp).toLowerCase() !== dir.toLowerCase() || path.basename(rp) !== n) { header({ n, err: 'outside', size: 0 }); continue; }
    let st;
    try { st = fs.statSync(rp); } catch (e) { header({ n, err: 'missing', size: 0 }); continue; }
    if (!st.isFile() || st.size > MAX_FILE) { header({ n, err: 'bad-file', size: 0 }); continue; }
    const buf = fs.readFileSync(rp);
    header({ n, size: buf.length });
    process.stdout.write(buf);
  }
  process.stdout.write('@@END\n');
}

(async () => {
  try {
    const op = String(REQ.op || '');
    if (op === 'fetch') { fetchFiles(REQ.names); return; }
    let data;
    if (op === 'health') {
      data = await health();
    } else if (op === 'list') {
      data = list(Number(REQ.from), Number(REQ.to), !!REQ.tsOnly);
    } else if (op === 'day') {
      data = list(Number(REQ.from), Number(REQ.to), false);
      try { data.lines = await transcripts(Number(REQ.from), Number(REQ.to), ''); data.txErr = null; }
      catch (e) { data.lines = null; data.txErr = errInfo(e); }
      try { data.health = await health(); } catch (e) { data.health = null; }
    } else if (op === 'search') {
      const q = String(REQ.q || '').slice(0, 200);
      if (!q.trim()) throw fail('bad', 'empty query');
      data = { lines: await transcripts(Number(REQ.from), Number(REQ.to), q) };
    } else {
      throw fail('bad', 'unknown op');
    }
    out({ ok: true, data });
  } catch (e) {
    out({ ok: false, error: errInfo(e) });
  }
})();
