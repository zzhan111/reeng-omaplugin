pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import "Util.js" as U

// 数据桥客户端（顶栏、面板、完整窗口共用一份）。
// 只有界面真正需要数据时（打开面板或窗口）才启动数据桥；登录时不在后台拉起任何进程。
Singleton {
  id: rc

  readonly property string demo: Quickshell.env("REENG_DEMO") || Quickshell.env("RECALL_DEMO") || ""
  // 与数据桥同一套规则：REENG_RUN_DIR 优先（测试与隔离验收用），否则 $XDG_RUNTIME_DIR/io.github.zzhan111.reeng[-demo]
  readonly property string runDir: Quickshell.env("REENG_RUN_DIR") || Quickshell.env("RECALL_RUN_DIR") || ((Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/io.github.zzhan111.reeng" + (demo !== "" ? "-demo" : ""))
  readonly property string bridgePath: decodeURIComponent(Qt.resolvedUrl("../bin/reeng-bridge").toString().replace(/^file:\/\//, ""))
  // 录音中断提醒：默认关（需定时问 WIN，验收后再决定是否默认开）
  property bool recordingAlert: (Quickshell.env("REENG_RECORDING_ALERT") || Quickshell.env("RECALL_RECORDING_ALERT")) === "1"

  property bool wanted: false
  readonly property bool connected: sock.connected
  property bool spawning: false
  property int attempts: 0
  property var status: ({ win: "unknown" })
  property var player: ({ state: "idle" })
  property real skew: 0
  property var days: ({})
  property int daysRev: 0
  property var dayCache: ({})
  property var dayLoading: ({})
  property int dayRev: 0
  property var lastToast: null
  property int seq: 0
  property var pending: ({})
  property var queue: []
  property string lastError: ""

  signal toast(var data)
  signal dayLoaded(string date)

  function now() { return Date.now() + skew }
  function today() { return U.dateKey(now()) }

  Socket {
    id: sock
    path: rc.runDir + "/bridge.sock"
    connected: false
    parser: SplitParser { onRead: data => rc._line(data) }
    onConnectedChanged: {
      if (connected) {
        rc.attempts = 0
        rc.spawning = false
        var q = rc.queue
        rc.queue = []
        for (var i = 0; i < q.length; i++) rc._send(q[i])
        rc.call("hello", {}, function(ok, d) {
          if (!ok) return
          rc.skew = d.now - Date.now()
          rc.status = d.status
          rc.player = d.player
        })
      } else if (rc.wanted) {
        retry.restart()
      }
    }
    onError: function(e) {
      if (!rc.wanted) return
      if (!rc.spawning || rc.attempts % 10 === 9) rc.spawn()
      retry.restart()
    }
  }

  Timer { id: retry; interval: 250; onTriggered: rc.connect() }

  function start() { wanted = true; connect() }

  function connect() {
    if (sock.connected) return
    attempts++
    sock.connected = false
    sock.connected = true
  }

  function spawn() {
    spawning = true
    var cmd = ["/usr/bin/python3", "-I", bridgePath]
    if (demo !== "") cmd = cmd.concat(["--demo", demo])
    cmd.push("serve")
    Quickshell.execDetached(cmd)
  }

  function _send(msg) {
    sock.write(JSON.stringify(msg) + "\n")
    sock.flush()
  }

  function call(cmd, args, cb) {
    seq++
    var msg = { id: seq, cmd: cmd, args: args || {} }
    if (cb) { var p = pending; p[seq] = cb; pending = p }
    if (sock.connected) _send(msg)
    else { var q = queue; q.push(msg); queue = q; start() }
  }

  function _line(line) {
    var m
    try { m = JSON.parse(line) } catch (e) { return }
    if (m.event) {
      if (m.event === "player") {
        player = m.data
        var t = m.data.toast
        if (t && (!lastToast || lastToast.at !== t.at)) { lastToast = t; rc.toast(t) }
      } else if (m.event === "status") {
        status = m.data
      }
      return
    }
    var cb = pending[m.id]
    if (cb) {
      var p = pending
      delete p[m.id]
      pending = p
      if (!m.ok) lastError = (m.error && m.error.code) || "error"
      cb(m.ok, m.ok ? m.data : m.error)
    }
  }

  // ---- 数据
  function loadDay(date, force, cb) {
    var cached = dayCache[date]
    if (cached && cb) cb(cached)
    if (cached && !force && (Date.now() - (cached._at || 0)) < 60000) return
    if (dayLoading[date]) return
    var l = dayLoading; l[date] = true; dayLoading = l
    call("day", { date: date }, function(ok, d) {
      var l2 = dayLoading; delete l2[date]; dayLoading = l2
      if (!ok) { if (cb && !cached) cb(null, d); return }
      d._at = Date.now()
      var c = Object.assign({}, dayCache); c[date] = d; dayCache = c
      if (d.status) status = d.status
      dayRev++
      rc.dayLoaded(date)
      if (cb) cb(d)
    })
  }

  function loadDays(from, to) {
    call("days", { from: from, to: to }, function(ok, d) {
      if (!ok) return
      var all = Object.assign({}, days)
      for (var k in d.days) all[k] = d.days[k]
      days = all
      daysRev++
    })
  }

  function refreshStatus(cb) { call("status", {}, function(ok, d) { if (ok) status = d; if (cb) cb(ok, d) }) }
  function search(q, from, to, src, cb) { call("search", { q: q, from: from, to: to, src: src }, cb) }

  // ---- 播放
  function play(date, ms, lane, lanes, onlyText) { call("play", { date: date, ms: Math.round(ms), lane: lane || null, lanes: lanes || null, onlyText: !!onlyText }) }
  function toggle() { call("toggle") }
  function pause() { call("pause") }
  function resume() { call("resume") }
  function seek(ms) { call("seek", { ms: Math.round(ms) }) }
  function seekRel(d) { call("seekRel", { deltaMs: d }) }
  function setSpeed(r) { call("speed", { rate: r }) }
  function setMute(on) { call("mute", { on: on }) }
  function setContinuous(on) { call("continuous", { on: on }) }
  function jumpRun(dir) { call("jumpRun", { dir: dir }) }
  function stop() { call("stop") }

  readonly property bool active: player && (player.state === "playing" || player.state === "paused" || player.state === "loading")
  readonly property bool playing: player && player.state === "playing"
  // 播放位置在两次事件之间按速度外推，进度条不卡顿
  property real tick: 0
  Timer { interval: 100; repeat: true; running: rc.playing; onTriggered: rc.tick = Date.now() }
  function posMs() {
    var p = player
    if (!p || p.posMs === null || p.posMs === undefined) return -1
    if (p.state !== "playing") return p.posMs
    var dt = Math.max(0, Math.min(1500, (tick || Date.now()) - p.at))
    return Math.min(p.runE || 1e15, p.posMs + dt * (p.speed || 1))
  }
}
