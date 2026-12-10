import QtQuick
import Quickshell
import "."
import "Util.js" as U

// 完整回溯：≥1100 三区 / 600–1099 两区 / <600 单栏（见 design/wireframes/04–11）
FocusScope {
  id: mv
  signal closeRequested()
  focus: true

  // ---------------- 状态
  property string date: ""
  property bool autoDate: true
  readonly property var day: { ReEng.dayRev; return date ? (ReEng.dayCache[date] || null) : null }
  property bool dayFailed: false
  property string src: "all"
  property bool onlyText: false
  property bool compress: false
  property string zoomLevel: "4h"
  property real viewS: 0
  property real viewE: 0
  property string selKey: ""
  property real pendingMs: -1
  property string q: ""
  property string range: "7d"
  property var results: null
  property bool searchBusy: false
  property real hitMs: -1
  property string tab: "list"
  property string page: "list"
  property bool helpOpen: false
  property bool dateOpen: false
  property bool speedOpen: false
  property bool filtersOpen: false
  property bool newestFirst: false
  property var hover: null
  property point hoverPt: Qt.point(0, 0)
  property Item speedAnchor: null

  // 键盘焦点区域（线稿 10）：Tab 按“从上到下、从左到右”走 8 个区域，区域内用方向键，↵ 执行。
  //   1 搜索  2 日期  3 来源 / 筛选  4 日历  5 时间线  6 片段  7 转写  8 播放条
  // 鼠标点击只记下点在了哪个区域（Tab 从那里接着走），不显示焦点环；键盘移动才显示。
  property int region: 0
  property int sub: 0              // 按钮组区域（日期、来源、播放条）里当前的按钮
  property bool kbNav: false
  property string calCursor: ""    // 日历区域的光标
  property string popCursor: ""    // 日期弹层里的光标
  property int ringTick: 0
  // 选中卡跟随播放器：播放器换到下一段（] / 连续播放）时，原来选中的就是正在播的那张，就跟过去
  property string followKey: ""
  property bool followNext: false

  readonly property string mode: width >= 1100 ? "wide" : (width >= 600 ? "medium" : "narrow")
  readonly property real dayS: date ? U.dayStart(date) : 0
  readonly property real dayE: date ? U.dayStart(U.addDays(date, 1)) : 1
  readonly property bool isToday: date === ReEng.today()
  readonly property var items: {
    if (!day) return []
    var out = []
    for (var i = 0; i < day.items.length; i++) {
      var it = day.items[i]
      if (src !== "all" && it.lanes.indexOf(src) === -1) continue
      if (onlyText && it.n === 0) continue
      out.push(it)
    }
    return out
  }
  readonly property var selItem: { for (var i = 0; i < items.length; i++) if (items[i].key === selKey) return items[i]; return null }
  readonly property var hitsToday: {
    if (!results) return []
    var out = []
    for (var i = 0; i < results.groups.length; i++) if (results.groups[i].date === date) for (var j = 0; j < results.groups[i].hits.length; j++) out.push(results.groups[i].hits[j].ms)
    return out
  }
  readonly property bool searching: q.trim() !== ""
  readonly property bool filtered: src !== "all" || onlyText
  readonly property var p: ReEng.player
  readonly property real playPos: p && p.date === date && (p.state === "playing" || p.state === "paused" || p.state === "loading" || p.state === "ended") ? ReEng.posMs() : -1
  readonly property string playKey: p && p.date === date ? (p.runKey || "") : ""
  // 混播时同时在播的几段（两路）
  readonly property var playKeys: p && p.date === date ? (p.runKeys && p.runKeys.length ? p.runKeys : (p.runKey ? [p.runKey] : [])) : []
  onPlayKeyChanged: followPlayer()
  onItemsChanged: if (playKey) followPlayer()

  // ---------------- 外部入口
  function openWith(payload) {
    ReEng.start()
    region = 0
    kbNav = false
    var pl = payload || {}
    if (pl.q !== undefined) { q = String(pl.q).slice(0, 120); searchField.text = q }
    if (pl.src === "mic" || pl.src === "sys" || pl.src === "all") src = pl.src
    var d = /^\d{4}-\d{2}-\d{2}$/.test(String(pl.date || "")) ? String(pl.date) : ""
    if (d) { autoDate = false; setDate(d) } else if (!date) setDate(ReEng.today())
    if (pl.at && /^\d{2}:\d{2}(:\d{2})?$/.test(String(pl.at))) {
      var parts = String(pl.at).split(":")
      pendingMs = dayS + (Number(parts[0]) * 3600 + Number(parts[1]) * 60 + Number(parts[2] || 0)) * 1000
      if (day) applyPending()
    } else if (pl.ms) { pendingMs = Number(pl.ms); if (day) applyPending() }
    ReEng.loadDays(U.addDays(ReEng.today(), -45), ReEng.today())
    ReEng.refreshStatus()
    mv.forceActiveFocus()
  }

  function setDate(d) {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(d) || d > ReEng.today()) return
    if (d !== date) { selKey = ""; hover = null; if (pendingMs < 0) hitMs = -1 }
    date = d
    dayFailed = false
    ReEng.loadDay(d, false, function(res, err) { if (!res && err) mv.dayFailed = true })
    if (day) resetView()
  }

  function dateLabel(d) {
    if (!d) return ""
    return Tr.t("date.md").arg(Number(d.slice(5, 7))).arg(Number(d.slice(8))) + " " + Tr.t("wd." + U.weekday(d))
  }

  function applyPending() {
    if (pendingMs < 0 || !day) return
    var ms = pendingMs
    pendingMs = -1
    var best = null
    for (var i = 0; i < items.length; i++) if (items[i].s <= ms && ms < items[i].e) { best = items[i]; break }
    // 深链 / 面板“O” / 搜索命中带来的时刻：选中所在的卡，转写滚到那一句并标出来，Space / ↵ 从它前 2 秒播
    if (best) { selKey = best.key; centerOn(ms); hitMs = ms }
    tab = "tx"
    if (mode === "narrow" && best) page = "tx"
  }

  Connections {
    target: ReEng
    function onDayLoaded(d) {
      if (d !== mv.date) return
      if (mv.viewE <= mv.dayS || mv.viewS >= mv.dayE) mv.resetView()
      mv.applyPending()
    }
    function onDaysRevChanged() {
      if (!mv.autoDate) return
      var t = ReEng.today(), v = ReEng.days[t]
      if (v && v.sec > 0) return
      var keys = Object.keys(ReEng.days).filter(function(k) { return ReEng.days[k].sec > 0 && k <= t }).sort()
      if (keys.length) { mv.autoDate = false; mv.setDate(keys[keys.length - 1]) }
    }
    function onToast(t) { if (t && t.kind === "gap") toast.show(Tr.t("toast.gap").arg(U.dur(t.ms, Tr)).arg(U.hm(t.to))) }
  }

  // ---------------- 时间线视窗
  function span() { return zoomLevel === "1h" ? 3600000 : (zoomLevel === "4h" ? 4 * 3600000 : dayE - dayS) }
  function clampView(s) { var w = span(); return U.clamp(s, dayS, Math.max(dayS, dayE - w)) }
  function resetView() {
    if (selItem) { centerOn((selItem.s + selItem.e) / 2); return }
    var runs = day && day.runs.length ? day.runs : []
    var first = runs.length ? runs[0].s : dayS + 8 * 3600000
    viewS = clampView(first - 15 * 60000)
    viewE = viewS + span()
  }
  function centerOn(ms) { viewS = clampView(ms - span() / 2); viewE = viewS + span() }
  function setZoom(level, around) {
    var c = around !== undefined ? around : (viewS + viewE) / 2
    zoomLevel = level
    centerOn(c)
  }
  function zoomStep(dir) {
    var order = ["day", "4h", "1h"]
    var i = U.clamp(order.indexOf(zoomLevel) + dir, 0, 2)
    setZoom(order[i])
  }
  function panBy(dms) { viewS = clampView(viewS + dms); viewE = viewS + span() }

  // ---------------- 选择与播放
  function itemOfRun(key) { for (var i = 0; i < items.length; i++) if (items[i].runs.indexOf(key) !== -1) return items[i]; return null }
  function selectItem(it, keepView) {
    if (!it) return
    selKey = it.key
    hitMs = -1
    if (!keepView && (it.s < viewS || it.e > viewE)) centerOn((it.s + it.e) / 2)
    if (mode === "medium") tab = "tx"
  }
  // 来源为“全部”时不指定哪一路：卡里两路同时段都有就混播，只有一路就单路播（由数据桥决定）
  function laneFor(it) { return src !== "all" ? src : null }
  function playItem(it, ms) {
    if (!it) return
    selectItem(it, true)
    ReEng.play(date, ms !== undefined ? ms : it.s, laneFor(it), src !== "all" ? [src] : null, onlyText)
  }
  function followPlayer() {
    if (!playKey) return
    var it = itemOfRun(playKey)
    var prev = followKey
    followKey = it ? it.key : ""
    var force = followNext
    followNext = false
    if (!it || it.key === selKey) return
    if (force || selKey === "" || selKey === prev) {
      selKey = it.key
      hitMs = -1
      var at = ReEng.posMs()
      if (it.s < viewS || it.e > viewE) centerOn(at >= it.s && at < it.e ? at : it.s)
    }
  }
  // ] [ 与播放条上的上一段 / 下一段：在播时让播放器跳，选中卡跟着走；没在播时只移动选中
  function stepItem(dir) {
    if (ReEng.active) { followNext = true; ReEng.jumpRun(dir) }
    else list.step(dir)
  }
  function playSelectedOrFirst() {
    if (ReEng.active || (p && p.state === "ended")) { ReEng.toggle(); return }
    var it = selItem || (items.length ? items[0] : null)
    if (it) playItem(it, hitMs >= it.s && hitMs < it.e ? Math.max(it.s, hitMs - 2000) : undefined)
  }
  function onTrackPick(ms, lane, key, dbl) {
    var it = key ? itemOfRun(key) : null
    if (!it) return
    if (dbl) { playItem(it, ms); return }
    var wasSel = it.key === selKey
    selectItem(it, true)
    if (wasSel && playKey && it.runs.indexOf(playKey) !== -1) ReEng.seek(ms)
  }
  function onTrackScrub(ms, done) {
    if (!done) return
    if (playKey && selItem && selItem.runs.indexOf(playKey) !== -1) ReEng.seek(ms)
    else if (selItem) playItem(selItem, ms)
  }

  // ---------------- 搜索
  function rangeBounds() {
    var t = ReEng.today()
    if (range === "day") return [date || t, date || t]
    var n = range === "30d" ? 29 : (range === "90d" ? 89 : 6)
    return [U.addDays(t, -n), t]
  }
  Timer {
    id: searchTimer
    interval: 300
    onTriggered: {
      if (!mv.searching) { mv.results = null; return }
      var b = mv.rangeBounds(), qq = mv.q
      mv.searchBusy = true
      ReEng.search(qq, b[0], b[1], mv.src, function(ok, r) { if (qq !== mv.q) return; mv.searchBusy = false; mv.results = ok ? r : { groups: [], total: 0, remote: "failed" } })
    }
  }
  onQChanged: { hitMs = -1; searchTimer.restart() }
  onSrcChanged: if (searching) searchTimer.restart()
  onRangeChanged: if (searching) searchTimer.restart()
  function pickHit(h) {
    if (!h) return
    hitMs = h.ms
    if (h.date !== date) { pendingMs = h.ms; autoDate = false; setDate(h.date) }
    else { pendingMs = h.ms; applyPending(); hitMs = h.ms }
  }
  function activateHit(h) { pickHit(h); ReEng.play(h.date, h.ms - 2000, src !== "all" ? h.lane : null, src !== "all" ? [src] : null, false) }

  // ---------------- 键盘区域
  readonly property var regions: mode === "narrow" ? [1, 2, 3, 6, 7, 8] : [1, 2, 3, 4, 5, 6, 7, 8]
  function srcItems() {
    if (mode === "narrow") return [drawerSrc.itemAt(0), drawerSrc.itemAt(1), drawerSrc.itemAt(2), drawerOnly, drawerCompress]
    return [srcRep.itemAt(0), srcRep.itemAt(1), srcRep.itemAt(2), onlyRow]
  }
  function subCount(r) { return r === 2 ? 3 : (r === 3 ? srcItems().length : (r === 8 ? player.controls.length : 0)) }
  function ringTarget() {
    switch (region) {
    case 1: return searchField
    case 2: return [dateBack, dateBtn, dateFwd][sub] || null
    case 3: return srcItems()[sub] || null
    case 4: return mode === "wide" ? rail : week
    case 5: return dt
    case 6: return listBox
    case 7: return tx
    case 8: return player.controls[sub] || null
    }
    return null
  }
  function ringRect() {
    var t = ringTarget()
    if (!t || !t.visible || t.width <= 0) return { x: 0, y: 0, w: 0, h: 0 }
    var pt = t.mapToItem(mv, 0, 0)
    return { x: pt.x, y: pt.y, w: t.width, h: t.height }
  }
  function enterRegion(r, viaKey) {
    region = r
    sub = r === 8 ? Math.max(0, player.controls.indexOf(player.playButton)) : (r === 2 ? 1 : (r === 3 ? Math.max(0, ["all", "mic", "sys"].indexOf(src)) : 0))
    if (viaKey) kbNav = true
    if (r === 1) { searchField.focusIt(); return }
    if (searchField.editing) searchField.blur()
    mv.forceActiveFocus()
    if (r === 3 && mode === "narrow") filtersOpen = true
    if (r === 4) calCursor = date
    if (r === 6) { if (mode === "medium") tab = "list"; if (mode === "narrow") page = "list" }
    if (r === 7) { if (mode === "medium") tab = "tx"; if (mode === "narrow") page = "tx" }
  }
  function tabStep(dir) {
    var rs = regions, i = rs.indexOf(region)
    var n = i < 0 ? (dir > 0 ? 0 : rs.length - 1) : (i + dir + rs.length) % rs.length
    enterRegion(rs[n], true)
  }
  function inItem(it, x, y) {
    if (!it || !it.visible) return false
    var q = it.mapFromItem(mv, x, y)
    return q.x >= 0 && q.y >= 0 && q.x < it.width && q.y < it.height
  }
  // 鼠标按下：藏起焦点环，记下点在哪个区域
  function pointerAt(x, y) {
    kbNav = false
    var r = 0
    if (inItem(searchField, x, y)) r = 1
    else if (inItem(dateCtl, x, y)) r = 2
    else if (inItem(srcSeg, x, y) || inItem(onlyRow, x, y) || inItem(drawer, x, y)) r = 3
    else if (inItem(rail, x, y) || inItem(week, x, y)) r = 4
    else if (inItem(ov, x, y) || inItem(dt, x, y)) r = 5
    else if (inItem(listBox, x, y)) r = 6
    else if (inItem(tx, x, y)) r = 7
    else if (inItem(player, x, y)) r = 8
    if (r > 0) {
      region = r
      sub = 0
      var subs = r === 2 ? [dateBack, dateBtn, dateFwd] : (r === 3 ? srcItems() : (r === 8 ? player.controls : []))
      for (var i = 0; i < subs.length; i++) if (inItem(subs[i], x, y)) { sub = i; break }
    }
    if (r !== 1 && searchField.editing) { searchField.blur(); Qt.callLater(function() { mv.forceActiveFocus() }) }
  }
  function activateSub() {
    if (region === 2) {
      if (sub === 0) { autoDate = false; setDate(U.addDays(date, -1)) }
      else if (sub === 1) dateOpen = !dateOpen
      else if (date < ReEng.today()) { autoDate = false; setDate(U.addDays(date, 1)) }
    } else if (region === 3) {
      if (sub <= 2) src = ["all", "mic", "sys"][sub]
      else if (sub === 3) onlyText = !onlyText
      else compress = !compress
    } else if (region === 8) {
      var c = player.controls[sub]
      if (c === player.speedButton) { speedAnchor = c; speedOpen = !speedOpen }
      else player.activate(sub)
    }
  }
  function clampDay(d) { var t = ReEng.today(); return d > t ? t : d }
  // 弹层里的键：日期弹层（←→ 一天，↑↓ 一周；搜索时 ↑↓ 换范围），倍速菜单（↑↓ 换档）
  function popoverKey(k) {
    if (dateOpen) {
      if (k === Qt.Key_Left || k === Qt.Key_Right) { popCursor = clampDay(U.addDays(popCursor || date, k === Qt.Key_Right ? 1 : -1)); return true }
      if (k === Qt.Key_Up || k === Qt.Key_Down) {
        if (searching) {
          var rs = ["day", "7d", "30d", "90d"]
          range = rs[U.clamp(rs.indexOf(range) + (k === Qt.Key_Down ? 1 : -1), 0, rs.length - 1)]
        } else popCursor = clampDay(U.addDays(popCursor || date, k === Qt.Key_Down ? 7 : -7))
        return true
      }
      if (k === Qt.Key_Return || k === Qt.Key_Enter) { autoDate = false; setDate(popCursor || date); dateOpen = false; return true }
    } else if (speedOpen) {
      if (k === Qt.Key_Up || k === Qt.Key_Down) { speedStep(k === Qt.Key_Down ? 1 : -1); return true }
      if (k === Qt.Key_Return || k === Qt.Key_Enter) { speedOpen = false; return true }
    }
    return false
  }
  function speedStep(d) {
    var sp = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2], cur = sp.indexOf(p.speed || 1)
    ReEng.setSpeed(sp[U.clamp((cur < 0 ? 2 : cur) + d, 0, 6)])
  }
  // 区域内的方向键与回车；没处理的交给下面的全局键
  function regionKey(k, sh) {
    var fwd = Qt.application.layoutDirection === Qt.RightToLeft ? -1 : 1
    var lr = k === Qt.Key_Left ? -fwd : (k === Qt.Key_Right ? fwd : 0)
    var ud = k === Qt.Key_Up ? -1 : (k === Qt.Key_Down ? 1 : 0)
    var enter = k === Qt.Key_Return || k === Qt.Key_Enter
    if (region === 1) { if (enter) { searchField.focusIt(); return true } return false }
    if (region === 2 || region === 3 || region === 8) {
      if (lr) { sub = U.clamp(sub + lr, 0, subCount(region) - 1); return true }
      if (enter) { activateSub(); return true }
      return false
    }
    if (region === 4) {
      if (lr || ud) { calCursor = clampDay(U.addDays(calCursor || date, lr ? lr : ud * 7)); return true }
      if (enter) { autoDate = false; setDate(calCursor || date); return true }
      return false
    }
    if (region === 5) {
      if (lr) { panBy(lr * span() * (sh ? 1 : 0.25)); return true }
      if (ud) { zoomStep(ud < 0 ? 1 : -1); return true }
      if (enter) {
        if (selItem) playItem(selItem)
        else { for (var i = 0; i < items.length; i++) if (items[i].e > viewS && items[i].s < viewE) { selectItem(items[i], true); break } }
        return true
      }
      return false
    }
    if (region === 7) {
      if (ud) { tx.cursorStep(ud); return true }
      if (enter) { tx.playCursor(); return true }
      return false
    }
    return false
  }

  // ---------------- 键盘（输入框聚焦时字母键用来打字）
  Keys.onPressed: function(e) {
    var k = e.key, sh = e.modifiers & Qt.ShiftModifier, ctrl = e.modifiers & Qt.ControlModifier
    var t = e.text
    if (k === Qt.Key_Tab || k === Qt.Key_Backtab) { if (!helpOpen) tabStep(k === Qt.Key_Backtab || sh ? -1 : 1); e.accepted = true; return }
    if (!helpOpen && (dateOpen || speedOpen) && popoverKey(k)) { e.accepted = true; return }
    // 区域内的方向键与回车只在键盘导航时生效（焦点环可见）；鼠标点过之后仍按全局键处理
    if (!helpOpen && region > 0 && kbNav && regionKey(k, sh)) { e.accepted = true; return }
    if (k === Qt.Key_Escape) {
      if (helpOpen) helpOpen = false
      else if (speedOpen) speedOpen = false
      else if (dateOpen) dateOpen = false
      else if (filtersOpen) filtersOpen = false
      else if (q !== "") { searchField.text = "" }
      else if (mode === "narrow" && page === "tx") page = "list"
      else closeRequested()
    } else if (k === Qt.Key_Space) playSelectedOrFirst()
    else if (k === Qt.Key_Left || k === Qt.Key_Right) {
      var dir = (k === Qt.Key_Right ? 1 : -1) * (Qt.application.layoutDirection === Qt.RightToLeft ? -1 : 1)
      if (ReEng.active) ReEng.seekRel(dir * (sh ? 30000 : 5000))
    } else if (t === "[" || t === "]") stepItem(t === "]" ? 1 : -1)
    else if (t === "," || t === ".") tx.lineStep(t === "." ? 1 : -1)
    else if (t === "-" || t === "=" || t === "+") speedStep(t === "-" ? -1 : 1)
    else if (t === "0") ReEng.setSpeed(1)
    else if (t === "l" || t === "L") ReEng.setContinuous(p.continuous === false)
    else if (k === Qt.Key_PageUp) { autoDate = false; setDate(U.addDays(date, -1)) }
    else if (k === Qt.Key_PageDown) { autoDate = false; setDate(U.addDays(date, 1)) }
    else if (t === "t" || t === "T") { autoDate = false; setDate(ReEng.today()) }
    else if (t === "d" || t === "D") dateOpen = !dateOpen
    else if (k === Qt.Key_Home) list.edge(false)
    else if (k === Qt.Key_End) list.edge(true)
    else if (k === Qt.Key_Up || k === Qt.Key_Down) { if (searching) results_.step(k === Qt.Key_Down ? 1 : -1); else list.step(k === Qt.Key_Down ? 1 : -1) }
    else if (k === Qt.Key_Return || k === Qt.Key_Enter) {
      var atHit = hitMs >= 0 && (searching || (selItem && hitMs >= selItem.s && hitMs < selItem.e))
      if (atHit) ReEng.play(date, hitMs - 2000, src !== "all" ? src : null, src !== "all" ? [src] : null, false)
      else if (selItem) playItem(selItem)
      if (mode === "narrow" && (atHit || selItem)) page = "tx"
    }
    else if (t === "/" || (ctrl && k === Qt.Key_F)) enterRegion(1, false)
    else if (t === "1") src = "all"
    else if (t === "2") src = "mic"
    else if (t === "3") src = "sys"
    else if (t === "h" || t === "H") onlyText = !onlyText
    else if (t === "z") zoomStep(1)
    else if (t === "Z") zoomStep(-1)
    else if (t === "g" || t === "G") compress = !compress
    else if (t === "c" || t === "C") tx.copyCurrent()
    else if (t === "?") helpOpen = !helpOpen
    else if (t === "r" || t === "R") refresh()
    else return
    e.accepted = true
  }

  // 预览 / 验收脚本用：按 JSON 驱动界面，返回不含转写内容的状态摘要
  function hhmm(t) { var p = String(t).split(":"); return (Number(p[0]) * 3600 + Number(p[1]) * 60 + Number(p[2] || 0)) * 1000 }
  function act(o) {
    if (o.date) { autoDate = false; setDate(o.date) }
    if (o.q !== undefined) searchField.text = o.q
    if (o.src) src = o.src
    if (o.onlyText !== undefined) onlyText = !!o.onlyText
    if (o.compress !== undefined) compress = !!o.compress
    if (o.zoom) setZoom(o.zoom)
    if (o.range) range = o.range
    if (o.center) centerOn(dayS + hhmm(o.center))
    if (o.select) { pendingMs = dayS + hhmm(o.select); applyPending() }
    if (o.hit !== undefined && results) { var hs = results_.hitsOnly; if (hs[o.hit]) pickHit(hs[o.hit]) }
    if (o.play) ReEng.play(date, dayS + hhmm(o.play), o.lane || null, src !== "all" ? [src] : null, onlyText)
    if (o.pause) ReEng.pause()
    if (o.stop) ReEng.stop()
    if (o.speed) ReEng.setSpeed(o.speed)
    if (o.help !== undefined) helpOpen = !!o.help
    if (o.dateOpen !== undefined) dateOpen = !!o.dateOpen
    if (o.speedOpen !== undefined) { speedAnchor = player.speedButton; speedOpen = !!o.speedOpen }
    if (o.scrub !== undefined) player.dragMs = o.scrub ? dayS + hhmm(o.scrub) : -1
    if (o.hover !== undefined) {
      hover = null
      if (o.hover) {
        var ms = dayS + hhmm(o.hover)
        for (var i = 0; i < day.runs.length; i++) if (day.runs[i].s <= ms && ms < day.runs[i].e && day.runs[i].lane === (o.lane || "sys")) hover = day.runs[i]
        hoverPt = dtTrack.mapToItem(mv, dtTrack.xOf(ms), dtTrack.laneY(o.lane || "sys") + dtTrack.laneH / 2)
      }
    }
    if (o.page) page = o.page
    if (o.tab) tab = o.tab
    if (o.follow !== undefined) tx.follow = !!o.follow
    if (o.region !== undefined) enterRegion(o.region, true)
    // 只读定位（真实鼠标点击用）：时间线上某时刻、转写第几句、播放条某比例的窗口坐标
    if (o.locate) {
      var lm = dayS + hhmm(o.locate), lp = dtTrack.mapToItem(mv, dtTrack.xOf(lm), dtTrack.laneY(o.lane || "mic") + dtTrack.laneH / 2)
      return JSON.stringify({ x: Math.round(lp.x), y: Math.round(lp.y), inView: lm >= viewS && lm <= viewE })
    }
    if (o.line !== undefined) return JSON.stringify(tx.lineRect(o.line, mv))
    if (o.barAt !== undefined) {
      var bp = player.barItem.mapToItem(mv, player.barItem.width * o.barAt, player.barItem.height / 2)
      return JSON.stringify({ x: Math.round(bp.x), y: Math.round(bp.y) })
    }
    if (o.locateItem !== undefined) {
      var bi = banner.visible ? banner.mapToItem(mv, banner.width - Theme.s(40), banner.height / 2) : null
      return JSON.stringify({ retry: bi ? { x: Math.round(bi.x), y: Math.round(bi.y) } : null })
    }
    if (o.sub !== undefined) sub = o.sub
    return JSON.stringify({ mode: mode, date: date, sel: selItem ? U.hm(selItem.s) : "", items: items.length,
                            region: region, sub: sub, ring: ring.visible, focusSearch: searchField.editing,
                            playItem: playKey && itemOfRun(playKey) ? U.hm(itemOfRun(playKey).s) : "", mix: !!p.mix,
                            lanes: p.lanes || [], tab: tab, page: page, view: U.hm(viewS) + "-" + U.hm(viewE),
                            txCursor: tx.kbCursor, calCursor: calCursor, popCursor: popCursor, range: range, speedOpen: speedOpen,
                            txCur: tx.cur, txLines: tx.lines.length, posMs: ReEng.posMs(), err: p.error ? p.error.code : "",
                            runS: p.runS || 0, runE: p.runE || 0,
                            msg: (ReEng.status.message || "").slice(0, 40),
                            runs: day ? day.stats.runs : -1, player: p.state, pos: U.hms(ReEng.posMs()), speed: p.speed,
                            status: ReEng.status.win, banner: bannerKind, results: results ? results.total : -1,
                            src: src, onlyText: onlyText, zoom: zoomLevel, compress: compress, help: helpOpen,
                            dateOpen: dateOpen, q: q !== "" ? "(set)" : "", continuous: p.continuous })
  }

  function refresh() {
    ReEng.refreshStatus()
    if (date) ReEng.loadDay(date, true)
    ReEng.loadDays(U.addDays(ReEng.today(), -45), ReEng.today())
    if (searching) searchTimer.restart()
  }

  function statusText() {
    var st = ReEng.status || {}
    if (st.win === "online") return Tr.t("status.online").arg(st.lastSync ? U.hm(st.lastSync) : "--")
    if (st.win === "offline") return Tr.t("status.offline").arg(st.lastSync ? U.hm(st.lastSync) : "--")
    if (st.win === "error") return Tr.t("status.error")
    if (st.win === "unconfigured") return Tr.t("status.unconfigured")
    return Tr.t("status.connecting")
  }
  readonly property color statusDot: ReEng.status.win === "online" ? Theme.ok : (ReEng.status.win === "error" ? Theme.err : (ReEng.status.win === "offline" ? Theme.faint : Theme.warn))

  readonly property string bannerKind: {
    var st = ReEng.status || {}
    if (st.win === "unconfigured") return "config"
    if (st.win === "offline" || (day && day.error && day.error.code === "offline")) return "offline"
    if (day && (day.txError || (!day.txOk && day.source === "win"))) return "tx"
    if (day && day.error && day.source !== "win") return "err"
    if (ReEng.recordingAlert && isToday && st.stalledMin !== null && st.stalledMin !== undefined && st.stalledMin >= 15) return "stalled"
    return ""
  }

  // ================= 版面 =================
  Rectangle { anchors.fill: parent; color: Theme.bg }

  // 头部
  Item {
    id: header
    width: parent.width
    height: Theme.s(44)
    ReEngIcon { id: logo; x: Theme.s(14); width: Theme.s(16); height: width; anchors.verticalCenter: parent.verticalCenter; color: Theme.fg }
    T { id: ttl; anchors.left: logo.right; anchors.leftMargin: Theme.s(8); anchors.verticalCenter: parent.verticalCenter; text: Tr.t("app.name"); font.pixelSize: Theme.title; font.weight: Font.DemiBold }
    T { id: subTitle; visible: mv.mode !== "narrow"; anchors.left: ttl.right; anchors.leftMargin: Theme.s(8); anchors.verticalCenter: parent.verticalCenter; text: Tr.t("app.sub"); color: Theme.dim; font.pixelSize: Theme.small }
    Chip {
      anchors.left: mv.mode === "narrow" ? ttl.right : subTitle.right; anchors.leftMargin: Theme.s(14); anchors.verticalCenter: parent.verticalCenter
      text: mv.mode === "narrow" ? "" : mv.statusText(); dot: mv.statusDot
      MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: ReEng.refreshStatus() }
    }
    Row {
      anchors.right: parent.right; anchors.rightMargin: Theme.s(10); anchors.verticalCenter: parent.verticalCenter
      spacing: Theme.s(4)
      Chip { visible: ReEng.demo !== ""; text: Tr.t("demo.badge").arg(ReEng.demo); tint: Theme.warn; anchors.verticalCenter: parent.verticalCenter }
      Btn { flat: true; g: ""; onClicked: mv.helpOpen = true }
      Btn { flat: true; g: ""; onClicked: mv.refresh() }
      Btn { flat: true; g: ""; onClicked: mv.closeRequested() }
    }
    Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: Theme.line }
  }

  // 筛选条
  Item {
    id: filterBar
    anchors.top: header.bottom
    width: parent.width
    height: mv.mode === "narrow" ? Theme.s(84) : Theme.s(46)
    SearchField {
      id: searchField
      x: Theme.s(12); y: Theme.s(8)
      width: mv.mode === "wide" ? Theme.s(300) : (mv.mode === "medium" ? Math.min(Theme.s(260), parent.width * 0.32) : parent.width - Theme.s(110))
      count: mv.searchBusy ? "…" : (mv.results ? Tr.t("search.count").arg(mv.results.total) : "")
      onTextChanged: mv.q = text
      onNext: function(back) { results_.step(back ? -1 : 1) }
      onEscaped: mv.forceActiveFocus()
      onTabbed: function(dir) { mv.forceActiveFocus(); mv.region = 1; mv.tabStep(dir) }
      // ↓ 离开搜索框到片段 / 结果区域；还没选中时选第一项
      onMoved: function(dy) {
        if (dy < 0) return
        mv.enterRegion(6, true)
        if (mv.searching ? mv.hitMs < 0 : mv.selKey === "") (mv.searching ? results_ : list).step(1)
      }
    }
    Btn { visible: mv.mode === "narrow"; anchors.right: parent.right; anchors.rightMargin: Theme.s(12); y: Theme.s(10); text: Tr.t("filter.button") + (mv.filtered ? " · " + ((mv.src !== "all" ? 1 : 0) + (mv.onlyText ? 1 : 0)) : ""); checked: mv.filtersOpen; onClicked: mv.filtersOpen = !mv.filtersOpen }
    Row {
      id: dateCtl
      x: mv.mode === "narrow" ? Theme.s(12) : searchField.x + searchField.width + Theme.s(12)
      y: mv.mode === "narrow" ? Theme.s(48) : Theme.s(8)
      spacing: Theme.s(4)
      Btn { id: dateBack; g: ""; size: Theme.small; implicitHeight: Theme.s(30); onClicked: { mv.autoDate = false; mv.setDate(U.addDays(mv.date, -1)) } }
      Btn {
        id: dateBtn
        g: ""; text: mv.dateLabel(mv.date); implicitHeight: Theme.s(30); checked: mv.dateOpen
        implicitWidth: mv.mode === "narrow" ? filterBar.width - Theme.s(100) : Theme.s(150)
        onClicked: mv.dateOpen = !mv.dateOpen
      }
      Btn { id: dateFwd; g: ""; size: Theme.small; implicitHeight: Theme.s(30); enabled: mv.date < ReEng.today(); onClicked: { mv.autoDate = false; mv.setDate(U.addDays(mv.date, 1)) } }
    }
    Row {
      id: srcSeg
      visible: mv.mode !== "narrow"
      x: dateCtl.x + dateCtl.width + Theme.s(12); y: Theme.s(8)
      spacing: 0
      Repeater {
        id: srcRep
        model: [["all", "", "src.all"], ["mic", "", "src.mic"], ["sys", "", "src.sys"]]
        delegate: Btn {
          required property var modelData
          implicitHeight: Theme.s(30)
          g: modelData[1]
          text: mv.mode === "wide" || modelData[0] === "all" ? Tr.t(modelData[2]) : ""
          checked: mv.src === modelData[0]
          radius: 0
          onClicked: mv.src = modelData[0]
        }
      }
    }
    Row {
      id: onlyRow
      visible: mv.mode !== "narrow"
      x: srcSeg.x + srcSeg.width + Theme.s(12); y: Theme.s(14)
      spacing: Theme.s(6)
      Rectangle { width: Theme.s(16); height: width; radius: 3; color: mv.onlyText ? Theme.accent : "transparent"; border.width: 1; border.color: mv.onlyText ? Theme.accent : Theme.faint
        Glyph { anchors.centerIn: parent; visible: mv.onlyText; g: ""; color: Theme.bg; font.pixelSize: Theme.caption }
        MouseArea { anchors.fill: parent; anchors.margins: -4; cursorShape: Qt.PointingHandCursor; onClicked: mv.onlyText = !mv.onlyText } }
      T { text: Tr.t("filter.onlyText"); color: Theme.dim; font.pixelSize: Theme.small
          MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: mv.onlyText = !mv.onlyText } }
    }
    T {
      visible: mv.mode === "wide" && (mv.filtered || mv.searching)
      anchors.right: parent.right; anchors.rightMargin: Theme.s(14); y: Theme.s(15)
      text: Tr.t("filter.clear"); color: Theme.accent; font.pixelSize: Theme.small
      MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: { mv.src = "all"; mv.onlyText = false; searchField.text = "" } }
    }
    Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: Theme.line }
  }

  // 窄窗口：筛选抽屉
  Rectangle {
    id: drawer
    anchors.top: filterBar.bottom
    width: parent.width
    height: visible ? Theme.s(86) : 0
    visible: mv.mode === "narrow" && mv.filtersOpen
    color: Theme.fill
    Column {
      x: Theme.s(12); y: Theme.s(8); spacing: Theme.s(8)
      Row { spacing: 0
        Repeater { id: drawerSrc; model: [["all", "", "src.all"], ["mic", "", "src.mic"], ["sys", "", "src.sys"]]
          delegate: Btn { required property var modelData; implicitHeight: Theme.s(28); g: modelData[1]; text: Tr.t(modelData[2]); checked: mv.src === modelData[0]; radius: 0; onClicked: mv.src = modelData[0] } } }
      Row { spacing: Theme.s(14)
        Btn { id: drawerOnly; text: Tr.t("filter.onlyText"); checked: mv.onlyText; implicitHeight: Theme.s(26); onClicked: mv.onlyText = !mv.onlyText }
        Btn { id: drawerCompress; text: Tr.t("filter.compress"); checked: mv.compress; implicitHeight: Theme.s(26); onClicked: mv.compress = !mv.compress }
        Btn { visible: mv.filtered || mv.searching; text: Tr.t("filter.clear"); flat: true; implicitHeight: Theme.s(26); onClicked: { mv.src = "all"; mv.onlyText = false; searchField.text = "" } } }
    }
  }

  // 两区：周条
  WeekStrip {
    id: week
    visible: mv.mode === "medium"
    anchors.top: drawer.bottom; anchors.topMargin: visible ? Theme.s(8) : 0
    x: Theme.s(12); width: parent.width - Theme.s(24)
    height: visible ? Theme.s(38) : 0
    date: mv.date
    cursor: mv.calCursor
    showCursor: mv.kbNav && mv.region === 4
    onPicked: function(d) { mv.autoDate = false; mv.setDate(d) }
  }

  Banner {
    id: banner
    anchors.top: week.bottom; anchors.topMargin: visible ? Theme.s(8) : 0
    x: Theme.s(12); width: parent.width - Theme.s(24)
    height: visible ? implicitHeight : 0
    visible: mv.bannerKind !== ""
    kind: mv.bannerKind === "offline" || mv.bannerKind === "config" ? "info" : (mv.bannerKind === "stalled" ? "warn" : "err")
    text: mv.bannerKind === "config" ? Tr.t("banner.config")
        : mv.bannerKind === "offline" ? Tr.t("banner.offline").arg((ReEng.status.message || "").slice(0, 60))
        : mv.bannerKind === "tx" ? Tr.t("banner.tx").arg(mv.day && mv.day.txError ? mv.day.txError.code : (ReEng.status.code || "?"))
        : mv.bannerKind === "stalled" ? Tr.t("banner.stalled").arg(ReEng.status.stalledMin)
        : Tr.t("banner.err").arg(mv.day && mv.day.error ? mv.day.error.code : "")
    actions: [{ label: Tr.t("action.retry"), key: "retry" }]
    onAction: mv.refresh()
  }

  // 主体
  Item {
    id: body
    anchors.top: banner.bottom; anchors.topMargin: Theme.s(4)
    anchors.bottom: player.top
    width: parent.width

    CalendarRail {
      id: rail
      clip: true          // 日子列表放不下时不要透到下面的播放条上
      visible: mv.mode === "wide"
      width: visible ? Theme.s(228) : 0
      height: parent.height
      date: mv.date
      cursor: mv.calCursor
      showCursor: mv.kbNav && mv.region === 4
      onPicked: function(d) { mv.autoDate = false; mv.setDate(d) }
      Rectangle { anchors.right: parent.right; width: 1; height: parent.height; color: Theme.line }
    }

    Item {
      id: main
      anchors.left: rail.right
      anchors.right: parent.right
      height: parent.height
      readonly property real pad: Theme.s(14)

      // 全天条
      Item {
        id: ov
        visible: !(mv.mode === "narrow" && mv.page === "tx")
        x: main.pad; y: Theme.s(6)
        width: main.width - main.pad * 2
        height: visible ? (mv.mode === "narrow" ? Theme.s(58) : Theme.s(76)) : 0
        T { id: ovTitle; width: parent.width; font.pixelSize: Theme.small; color: Theme.dim
            text: mv.day ? mv.dateLabel(mv.date) + " · " + Tr.t("ov.stats").arg(U.dur(mv.day.stats.recMs, Tr)).arg(mv.day.stats.items).arg(mv.day.stats.withText) : mv.dateLabel(mv.date) }
        Glyph { id: micL; visible: mv.mode !== "narrow"; y: ovTrack.y - 2; g: ""; font.pixelSize: Theme.caption; width: Theme.s(16) }
        Glyph { visible: mv.mode !== "narrow"; y: ovTrack.y + ovTrack.laneH + ovTrack.gap - 2; g: ""; font.pixelSize: Theme.caption; width: Theme.s(16) }
        LaneTrack {
          id: ovTrack
          x: mv.mode === "narrow" ? 0 : Theme.s(22)
          y: ovTitle.height + Theme.s(10)
          width: parent.width - x
          laneH: mv.mode === "narrow" ? Theme.s(8) : Theme.s(11)
          gap: Theme.s(3)
          day: mv.day
          t0: mv.mode === "narrow" ? mv.dayS + 6 * 3600000 : mv.dayS
          t1: mv.dayE
          src: mv.src
          onlyText: mv.onlyText
          selected: mv.selItem ? mv.selItem.runs : []
          playKey: mv.playKey
          playKeys: mv.playKeys
          playPos: mv.playPos
          hits: mv.hitsToday
          nowMs: mv.isToday ? ReEng.now() : -1
          showHiddenNote: false
          onPick: function(ms, lane, key, dbl) { mv.centerOn(ms); mv.onTrackPick(ms, lane, key, dbl) }
          onPan: function(dms) { mv.panBy(-dms) }
          // 视窗刷
          Rectangle {
            visible: mv.mode !== "narrow" && mv.zoomLevel !== "day"
            x: ovTrack.xOf(mv.viewS) - 2; y: -4
            width: Math.max(8, ovTrack.xOf(mv.viewE) - ovTrack.xOf(mv.viewS) + 4); height: ovTrack.height + 8
            radius: Theme.s(4)
            color: Theme.a(Theme.accent, 0.07)
            border.width: 1.5; border.color: Theme.accent
            MouseArea {
              anchors.fill: parent
              cursorShape: Qt.SizeAllCursor
              property real px: 0
              onPressed: function(m) { px = m.x }
              onPositionChanged: function(m) { if (pressed) { mv.panBy((m.x - px) / ovTrack.width * (ovTrack.t1 - ovTrack.t0)) } }
            }
          }
        }
        Repeater {
          model: mv.mode === "narrow" ? [6, 12, 18, 24] : [0, 3, 6, 9, 12, 15, 18, 21, 24]
          delegate: T {
            required property int modelData
            x: ovTrack.x + ovTrack.xOf(mv.dayS + modelData * 3600000) - width / 2
            y: ovTrack.y + ovTrack.height + Theme.s(3)
            text: U.pad2(modelData); font.pixelSize: Theme.caption; color: Theme.faint
          }
        }
      }

      // 放大时间线
      Item {
        id: dt
        visible: mv.mode !== "narrow"
        anchors.top: ov.bottom; anchors.topMargin: Theme.s(6)
        x: main.pad; width: main.width - main.pad * 2
        height: visible ? Theme.s(mv.mode === "wide" ? 168 : 138) : 0
        T { id: dtTitle; text: U.hm(mv.viewS) + " – " + (mv.viewE >= mv.dayE ? "24:00" : U.hm(mv.viewE)); font.weight: Font.DemiBold; font.pixelSize: Theme.sub }
        T { visible: mv.mode === "wide"; anchors.left: dtTitle.right; anchors.leftMargin: Theme.s(10); anchors.verticalCenter: dtTitle.verticalCenter; text: Tr.t("dt.hint"); color: Theme.faint; font.pixelSize: Theme.small; width: Math.max(0, parent.width - dtTitle.width - zoomRow.width - Theme.s(40)) }
        Row {
          id: zoomRow
          anchors.right: parent.right; anchors.verticalCenter: dtTitle.verticalCenter
          spacing: Theme.s(8)
          Row {
            spacing: 0
            Repeater { model: ["1h", "4h", "day"]
              delegate: Btn { required property string modelData; implicitHeight: Theme.s(22); size: Theme.small; text: Tr.t("zoom." + modelData); checked: mv.zoomLevel === modelData; radius: 0; onClicked: mv.setZoom(modelData) } }
          }
          Btn { implicitHeight: Theme.s(22); size: Theme.small; text: Tr.t("filter.compress"); checked: mv.compress; onClicked: mv.compress = !mv.compress }
        }
        Glyph { y: dtTrack.y + dtTrack.laneH / 2 - height / 2; g: ""; font.pixelSize: Theme.small; width: Theme.s(16) }
        Glyph { y: dtTrack.y + dtTrack.laneH + dtTrack.gap + dtTrack.laneH / 2 - height / 2; g: ""; font.pixelSize: Theme.small; width: Theme.s(16) }
        Repeater {
          model: {
            var step = mv.span() <= 3600000 ? 600000 : (mv.span() <= 4 * 3600000 ? 1800000 : 3 * 3600000)
            var out = [], t = Math.ceil(mv.viewS / step) * step, lastX = -1e9
            var segs = dtTrack.segs
            for (; t <= mv.viewE; t += step) {
              if (mv.compress) {
                var inGap = false
                for (var i = 0; i < segs.length; i++) if (segs[i].gap && t > segs[i].t0 && t < segs[i].t1) inGap = true
                if (inGap) continue
              }
              var x = dtTrack.xOf(t)
              if (x - lastX < Theme.s(44)) continue
              lastX = x
              out.push(t)
            }
            return out
          }
          delegate: Item {
            required property var modelData
            x: dtTrack.x + dtTrack.xOf(modelData)
            y: dtTitle.height + Theme.s(6)
            T { x: -width / 2; text: U.hm(modelData); font.pixelSize: Theme.caption; color: Theme.faint }
            Rectangle { y: Theme.s(16); width: 1; height: dtTrack.height + Theme.s(6); color: Theme.line }
          }
        }
        LaneTrack {
          id: dtTrack
          x: Theme.s(22)
          y: dtTitle.height + Theme.s(26)
          width: parent.width - x
          laneH: mv.mode === "wide" ? Theme.s(48) : Theme.s(38)
          gap: Theme.s(8)
          labels: true
          compress: mv.compress
          day: mv.day
          t0: mv.viewS
          t1: mv.viewE
          src: mv.src
          onlyText: mv.onlyText
          selected: mv.selItem ? mv.selItem.runs : []
          playKey: mv.playKey
          playKeys: mv.playKeys
          playPos: mv.playPos
          hits: mv.hitsToday
          nowMs: mv.isToday ? ReEng.now() : -1
          onPick: function(ms, lane, key, dbl) { mv.onTrackPick(ms, lane, key, dbl) }
          onPan: function(dms) { mv.panBy(dms) }
          onZoom: function(f, ms) { mv.zoomStep(f < 1 ? 1 : -1) }
          onScrub: function(ms, done) { mv.onTrackScrub(ms, done) }
          onHoverRun: function(run, x, y) { mv.hover = run; mv.hoverPt = dtTrack.mapToItem(mv, x, y) }
          onHoverEnd: mv.hover = null
        }
      }

      // 下半：列表 | 转写（两区为标签页，单栏为推入页）
      Item {
        id: lower
        anchors.top: dt.bottom; anchors.topMargin: Theme.s(8)
        anchors.bottom: parent.bottom
        x: main.pad; width: main.width - main.pad * 2

        Row {
          id: tabs
          visible: mv.mode === "medium"
          height: visible ? Theme.s(28) : 0
          spacing: 0
          Btn { implicitHeight: Theme.s(26); text: (mv.searching ? Tr.t("tab.results") : Tr.t("tab.list")) + " " + (mv.searching ? (mv.results ? mv.results.total : "…") : mv.items.length); checked: mv.tab === "list"; radius: 0; onClicked: mv.tab = "list" }
          Btn { implicitHeight: Theme.s(26); text: Tr.t("tab.tx"); checked: mv.tab === "tx"; radius: 0; onClicked: mv.tab = "tx" }
        }
        Item {
          id: backRow
          visible: mv.mode === "narrow" && mv.page === "tx"
          width: parent.width; height: visible ? Theme.s(30) : 0
          Btn { flat: true; g: ""; text: Tr.t("tab.list"); onClicked: mv.page = "list"; anchors.verticalCenter: parent.verticalCenter }
        }
        LaneTrack {
          id: runTrack
          visible: mv.mode === "narrow" && mv.page === "tx" && mv.selItem !== null
          anchors.top: backRow.bottom; anchors.topMargin: visible ? Theme.s(10) : 0
          width: parent.width
          height: visible ? implicitHeight : 0
          laneH: Theme.s(18); gap: Theme.s(5)
          day: mv.day
          t0: mv.selItem ? mv.selItem.s : 0
          t1: mv.selItem ? mv.selItem.e : 1
          src: mv.src
          selected: mv.selItem ? mv.selItem.runs : []
          playKey: mv.playKey
          playKeys: mv.playKeys
          playPos: mv.playPos
          showHiddenNote: false
          onPick: function(ms, lane, key, dbl) { mv.onTrackPick(ms, lane, key, true) }
          onScrub: function(ms, done) { mv.onTrackScrub(ms, done) }
        }

        readonly property bool showList: mv.mode === "wide" || (mv.mode === "medium" && mv.tab === "list") || (mv.mode === "narrow" && mv.page === "list")
        readonly property bool showTx: mv.mode === "wide" || (mv.mode === "medium" && mv.tab === "tx") || (mv.mode === "narrow" && mv.page === "tx")
        readonly property real listW: mv.mode === "wide" ? Math.min(Theme.s(360), width * 0.4) : width

        Item {
          id: listBox
          visible: lower.showList
          anchors.top: tabs.bottom; anchors.topMargin: Theme.s(4)
          anchors.bottom: parent.bottom
          width: lower.listW
          Item {
            id: listHead
            visible: mv.mode === "wide"
            width: parent.width; height: visible ? Theme.s(24) : 0
            T { text: mv.searching ? Tr.t("search.head").arg(mv.q).arg(mv.results ? mv.results.total : "…").arg(mv.results ? mv.results.groups.length : "…") : Tr.t("list.head").arg(mv.items.length); font.weight: Font.DemiBold; width: parent.width - sortT.width - 10 }
            T { id: sortT; anchors.right: parent.right; text: mv.searching ? Tr.t("range." + mv.range) : Tr.t(mv.newestFirst ? "list.newest" : "list.oldest"); color: Theme.dim; font.pixelSize: Theme.small
                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: mv.searching ? (mv.dateOpen = true) : (mv.newestFirst = !mv.newestFirst) } }
          }
          ItemList {
            id: list
            visible: !mv.searching
            anchors.top: listHead.bottom; anchors.topMargin: Theme.s(4)
            anchors.bottom: parent.bottom
            width: parent.width
            items: mv.items
            selectedKey: mv.selKey
            newestFirst: mv.newestFirst
            compact: mv.mode === "narrow"
            onPicked: function(it) { mv.selectItem(it); if (mv.mode === "narrow") mv.page = "tx" }
            onActivated: function(it) { mv.playItem(it); if (mv.mode === "narrow") mv.page = "tx" }
          }
          SearchResults {
            id: results_
            visible: mv.searching
            anchors.top: listHead.bottom; anchors.topMargin: Theme.s(4)
            anchors.bottom: parent.bottom
            width: parent.width
            result: mv.results
            q: mv.q
            selectedMs: mv.hitMs
            onPicked: function(h) { mv.pickHit(h) }
            onActivated: function(h) { mv.activateHit(h) }
          }
          StateMessage {
            anchors.fill: list
            visible: mv.searching && mv.results && mv.results.total === 0
            g: ""
            title: Tr.t("search.none").arg(mv.q)
            body: mv.results && mv.results.remote === "failed" ? Tr.t("search.remoteFailed") : Tr.t("search.noneBody")
          }
          T { visible: mv.searching && mv.results && mv.results.remote === "failed" && mv.results.total > 0; anchors.bottom: parent.bottom; width: parent.width; text: Tr.t("search.partial"); color: Theme.warn; font.pixelSize: Theme.small }
        }
        Rectangle { visible: mv.mode === "wide"; x: lower.listW + Theme.s(8); anchors.top: parent.top; anchors.bottom: parent.bottom; width: 1; color: Theme.line }
        TranscriptView {
          id: tx
          visible: lower.showTx
          anchors.top: mv.mode === "narrow" ? runTrack.bottom : tabs.bottom
          anchors.topMargin: Theme.s(6)
          anchors.bottom: parent.bottom
          x: mv.mode === "wide" ? lower.listW + Theme.s(18) : 0
          width: mv.mode === "wide" ? lower.width - lower.listW - Theme.s(18) : lower.width
          day: mv.day
          item: mv.selItem
          src: mv.src
          q: mv.q
          focusMs: mv.hitMs
          showCursor: mv.kbNav && mv.region === 7
          onPlayNoText: mv.playItem(mv.selItem)
        }
      }

      // 当天状态：加载中 / 没有录音 / 筛选后为空
      Rectangle {
        anchors.fill: parent
        visible: !mv.day && !mv.dayFailed
        color: Theme.bg
        Column {
          x: main.pad; y: Theme.s(12); width: parent.width - main.pad * 2; spacing: Theme.s(12)
          Repeater { model: 2; delegate: Rectangle { required property int index; width: parent.width; height: Theme.s(14); radius: 4; color: Theme.fill2 } }
          Item { width: 1; height: Theme.s(16) }
          Repeater { model: 5; delegate: Rectangle { required property int index; width: parent.width * [0.62, 0.5, 0.58, 0.4, 0.55][index]; height: Theme.s(10); radius: 5; color: Theme.fill } }
          T { text: Tr.t("state.loading"); color: Theme.faint; font.pixelSize: Theme.small }
        }
      }
      Rectangle {
        anchors.fill: parent
        anchors.topMargin: mv.mode === "narrow" ? 0 : ov.height + Theme.s(10)
        visible: (!!mv.day && mv.day.stats.runs === 0) || mv.dayFailed
        color: Theme.bg
        readonly property var nearby: {
          ReEng.daysRev
          var ks = Object.keys(ReEng.days).filter(function(k) { return ReEng.days[k].sec > 0 }).sort()
          var prev = "", next = ""
          for (var i = 0; i < ks.length; i++) { if (ks[i] < mv.date) prev = ks[i]; else if (ks[i] > mv.date && !next) next = ks[i] }
          return [prev, next]
        }
        StateMessage {
          anchors.centerIn: parent
          width: parent.width
          g: mv.dayFailed ? "" : ""
          title: mv.dayFailed ? Tr.t("state.dayFailed") : Tr.t("state.norec.title").arg(mv.dateLabel(mv.date))
          body: mv.dayFailed ? Tr.t("state.dayFailed.body") : (mv.isToday ? Tr.t("state.norec.today") : Tr.t("state.norec.body"))
          actions: {
            var a = [], n = parent.nearby
            if (n[0]) a.push({ label: "‹ " + mv.dateLabel(n[0]) + "（" + U.dur(ReEng.days[n[0]].sec * 1000, Tr) + "）", key: "p:" + n[0] })
            if (n[1]) a.push({ label: mv.dateLabel(n[1]) + "（" + U.dur(ReEng.days[n[1]].sec * 1000, Tr) + "） ›", key: "n:" + n[1] })
            if (mv.dayFailed) a.push({ label: Tr.t("action.retry"), key: "retry", primary: true })
            return a
          }
          onAction: function(k) { if (k === "retry") mv.refresh(); else { mv.autoDate = false; mv.setDate(k.slice(2)) } }
        }
      }
      Rectangle {
        anchors.fill: parent
        anchors.topMargin: ov.height + (dt.visible ? dt.height : 0) + Theme.s(16)
        visible: !!mv.day && mv.day.stats.runs > 0 && mv.items.length === 0 && !mv.searching
        color: Theme.bg
        StateMessage {
          anchors.centerIn: parent
          width: parent.width
          g: ""
          title: Tr.t("state.filtered.title")
          body: Tr.t("state.filtered.body").arg(mv.day ? mv.day.stats.items : 0)
          chips: {
            var c = []
            if (mv.src !== "all") c.push({ label: Tr.t("chip.src").arg(Tr.t("src." + mv.src)), key: "src" })
            if (mv.onlyText) c.push({ label: Tr.t("filter.onlyText"), key: "text" })
            return c
          }
          actions: [{ label: Tr.t("filter.clear"), key: "clear", primary: true }]
          onChipClosed: function(k) { if (k === "src") mv.src = "all"; else mv.onlyText = false }
          onAction: { mv.src = "all"; mv.onlyText = false }
        }
      }
    }
  }

  PlayerBar {
    id: player
    anchors.bottom: parent.bottom
    width: parent.width
    item: mv.selItem
    date: mv.date
    compact: mv.mode === "narrow"
    showInfo: mv.mode === "wide"
    onPlayItem: mv.playSelectedOrFirst()
    onPrevItem: mv.stepItem(-1)
    onNextItem: mv.stepItem(1)
    onOpenSpeed: function(a) { mv.speedAnchor = a; mv.speedOpen = !mv.speedOpen }
  }

  // 悬停提示
  Rectangle {
    visible: mv.hover !== null
    x: U.clamp(mv.hoverPt.x + 14, 0, mv.width - width - 4)
    y: U.clamp(mv.hoverPt.y + 16, 0, mv.height - height - 4)
    width: Theme.s(260); height: tipCol.implicitHeight + Theme.s(16)
    radius: Theme.s(8); color: Theme.bg; border.width: 1; border.color: Theme.line
    Column {
      id: tipCol
      x: Theme.s(10); y: Theme.s(8); width: parent.width - Theme.s(20); spacing: 3
      T { width: parent.width; font.weight: Font.DemiBold; text: mv.hover ? U.hms(mv.hover.s) + " – " + U.hms(mv.hover.e) + " · " + U.dur(mv.hover.e - mv.hover.s, Tr) : "" }
      T { width: parent.width; color: Theme.dim; font.pixelSize: Theme.small
          text: mv.hover ? Tr.t(mv.hover.lane === "sys" ? "lane.sys" : "lane.mic") + " · " + (mv.hover.textonly ? Tr.t("state.textonly.short") : (mv.hover.n > 0 ? Tr.t("tip.lines").arg(mv.hover.n) : Tr.t("state.notext.short"))) + " · " + (mv.hover.cachedFrac > 0.99 ? Tr.t("tip.cached") : (mv.hover.cachedFrac > 0 ? Tr.t("tip.partCached") : Tr.t("tip.notCached"))) : "" }
      T { visible: !!mv.hover && mv.hover.n > 0; width: parent.width; color: Theme.dim; font.pixelSize: Theme.small; text: mv.hover ? "“" + mv.hover.title + "”" : "" }
      T { width: parent.width; color: Theme.faint; font.pixelSize: Theme.caption; text: Tr.t("tip.keys") }
    }
  }

  // 弹层
  MouseArea { anchors.fill: parent; visible: mv.dateOpen || mv.speedOpen; onClicked: { mv.dateOpen = false; mv.speedOpen = false } }
  DatePopover {
    visible: mv.dateOpen
    x: U.clamp(dateCtl.x, 4, mv.width - width - 4); y: filterBar.y + filterBar.height + 2
    date: mv.date
    cursor: mv.popCursor
    showCursor: mv.dateOpen
    searching: mv.searching
    range: mv.range
    width: Math.min(implicitWidth, mv.width - 8)
    onPickDate: function(d) { mv.autoDate = false; mv.setDate(d); mv.dateOpen = false }
    onPickRange: function(r) { mv.range = r }
  }
  SpeedMenu {
    visible: mv.speedOpen && mv.speedAnchor !== null
    readonly property point at: mv.speedAnchor ? mv.speedAnchor.mapToItem(mv, 0, 0) : Qt.point(0, 0)
    x: U.clamp(at.x + (mv.speedAnchor ? mv.speedAnchor.width : 0) - width, 4, mv.width - width - 4)
    y: at.y - height - Theme.s(8)
    current: mv.p.speed || 1
    onPicked: function(r) { ReEng.setSpeed(r); mv.speedOpen = false }
  }
  Toast { id: toast; anchors.horizontalCenter: parent.horizontalCenter; anchors.bottom: player.top; anchors.bottomMargin: Theme.s(12) }
  HelpOverlay { anchors.fill: parent; visible: mv.helpOpen; onClose: mv.helpOpen = false }

  // 焦点环：2px 强调色，外扩 2px；只在键盘移动后显示
  onDateOpenChanged: if (dateOpen) popCursor = date
  Timer { interval: 200; repeat: true; running: mv.kbNav && mv.region > 0 && mv.visible; onTriggered: mv.ringTick++ }
  Rectangle {
    id: ring
    readonly property var r: { mv.ringTick; mv.width; mv.height; mv.region; mv.sub; mv.mode; mv.tab; mv.page; mv.filtersOpen; return mv.ringRect() }
    visible: mv.kbNav && mv.region > 0 && r.w > 0 && !mv.helpOpen
    x: r.x - 4; y: r.y - 4; width: r.w + 8; height: r.h + 8
    radius: Theme.s(8)
    color: "transparent"
    border.width: 2
    border.color: Theme.accent
  }
  // 鼠标按下先经过这里（不拦截）：藏焦点环、记下区域
  MouseArea {
    anchors.fill: parent
    acceptedButtons: Qt.AllButtons
    onPressed: function(m) { mv.pointerAt(m.x, m.y); m.accepted = false }
  }
}
