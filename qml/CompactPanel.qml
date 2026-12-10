import QtQuick
import "."
import "Util.js" as U

// 紧凑面板内容（380 宽）：今天两路概览、搜索（近 7 天）、最近片段、迷你播放条（见 design/wireframes/03）
FocusScope {
  id: cp
  signal openFull(var payload)
  signal closeRequested()
  signal releaseFocus()          // 搜索框按 Tab：把键盘交还给面板的按键分发
  readonly property bool editing: search.editing
  property string q: ""
  property var results: null
  property bool busy: false
  property int sel: 0
  property bool returned: false
  readonly property string today: ReEng.today()
  readonly property string yday: U.addDays(today, -1)
  readonly property var dT: { ReEng.dayRev; return ReEng.dayCache[today] || null }
  readonly property var dY: { ReEng.dayRev; return ReEng.dayCache[yday] || null }
  readonly property var recent: {
    var out = []
    var add = function(d, date) { if (!d) return; for (var i = 0; i < d.items.length; i++) out.push({ it: d.items[i], date: date }) }
    add(dT, today); add(dY, yday)
    out.sort(function(a, b) { return b.it.s - a.it.s })
    return out.slice(0, 5)
  }
  readonly property var hits: {
    var out = []
    if (!results) return out
    for (var i = 0; i < results.groups.length; i++) for (var j = 0; j < results.groups[i].hits.length; j++) out.push(results.groups[i].hits[j])
    return out
  }
  readonly property bool searching: q.trim() !== ""
  // 面板最高 560：播放中留出迷你播放条的位置
  readonly property int maxRows: ReEng.active || p.state === "ended" || p.state === "error" ? (searching ? 3 : 4) : 5
  readonly property int rowCount: searching ? Math.min(hits.length, maxRows) : Math.min(recent.length, maxRows)
  readonly property var p: ReEng.player

  function activate() {
    ReEng.start()
    ReEng.loadDay(today, true)
    ReEng.loadDay(yday, false)
    ReEng.refreshStatus()
    sel = 0
  }
  // 面板没有来源筛选：不指定哪一路，同一时段两路都有就混播，只有一路就单路播
  function playRow(i) {
    if (searching) { var h = hits[i]; if (h) ReEng.play(h.date, h.ms - 2000, null, null, false) }
    else { var r = recent[i]; if (r) ReEng.play(r.date, r.it.s, null, null, false) }
  }
  function moveSel(d) { if (rowCount) sel = U.clamp(sel + d, 0, rowCount - 1) }
  function space() { if (ReEng.active || p.state === "ended") ReEng.toggle(); else playRow(sel) }
  function full() {
    var pl = {}
    if (ReEng.active && p.date) { pl.date = p.date; pl.ms = ReEng.posMs() }
    else if (searching && hits[sel]) { pl.date = hits[sel].date; pl.ms = hits[sel].ms; pl.q = q }
    else if (recent[sel]) { pl.date = recent[sel].date; pl.ms = recent[sel].it.s }
    if (searching) pl.q = q
    openFull(pl)
  }
  function textKey(t) {
    if (t === "/") search.focusIt()
    else if (t === "o" || t === "O") full()
  }
  function focusSearch() { search.focusIt() }
  function setQuery(t) { search.text = t }
  function esc() { if (q !== "") search.text = ""; else closeRequested() }
  function dayLabel(date) { return date === today ? "" : (date === yday ? Tr.t("day.yesterday") + " " : date.slice(5) + " ") }

  Timer {
    id: st
    interval: 300
    onTriggered: {
      if (!cp.searching) { cp.results = null; return }
      var qq = cp.q
      cp.busy = true
      ReEng.search(qq, U.addDays(cp.today, -6), cp.today, "all", function(ok, r) { if (qq !== cp.q) return; cp.busy = false; cp.results = ok ? r : null; cp.sel = 0 })
    }
  }
  onQChanged: st.restart()

  implicitWidth: Theme.s(380)
  implicitHeight: col.implicitHeight + Theme.s(8)

  Column {
    id: col
    width: parent.width
    spacing: Theme.s(10)

    // 头部
    Item {
      width: parent.width; height: Theme.s(42)
      ReEngIcon { id: lg; width: Theme.s(16); height: width; y: Theme.s(4); color: Theme.fg }
      T { anchors.left: lg.right; anchors.leftMargin: Theme.s(8); anchors.verticalCenter: lg.verticalCenter; text: Tr.t("app.name"); font.pixelSize: Theme.title; font.weight: Font.DemiBold }
      Row { anchors.right: parent.right; y: 0; spacing: 2
        Chip { visible: ReEng.demo !== ""; text: Tr.t("demo.badge").arg(ReEng.demo); tint: Theme.warn; anchors.verticalCenter: parent.verticalCenter }
        Btn { flat: true; g: ""; onClicked: { cp.activate() } }
        Btn { flat: true; g: ""; onClicked: cp.full() } }
      Row {
        y: Theme.s(26); spacing: Theme.s(6)
        Rectangle { width: Theme.s(7); height: width; radius: width / 2; anchors.verticalCenter: parent.verticalCenter
                    color: ReEng.status.win === "online" ? Theme.ok : (ReEng.status.win === "error" ? Theme.err : (ReEng.status.win === "offline" ? Theme.faint : Theme.warn)) }
        T { font.pixelSize: Theme.small; color: ReEng.status.win === "error" ? Theme.err : Theme.dim
            text: ReEng.status.win === "online" ? Tr.t("status.online.short") : (ReEng.status.win === "offline" ? Tr.t("status.offline").arg(ReEng.status.lastSync ? U.hm(ReEng.status.lastSync) : "--") : (ReEng.status.win === "error" ? Tr.t("status.error") : (ReEng.status.win === "unconfigured" ? Tr.t("status.unconfigured") : Tr.t("status.connecting")))) }
      }
    }

    // 离线 / 出错
    Banner {
      width: parent.width
      visible: ReEng.status.win === "offline" || ReEng.status.win === "error" || ReEng.status.win === "unconfigured"
      kind: ReEng.status.win === "error" ? "err" : "info"
      text: ReEng.status.win === "error" ? Tr.t("panel.err") : (ReEng.status.win === "unconfigured" ? Tr.t("panel.config") : Tr.t("panel.offline"))
      actions: [{ label: Tr.t("action.retry"), key: "retry" }]
      onAction: cp.activate()
    }

    // 今天两路概览
    Rectangle {
      width: parent.width; height: Theme.s(76); radius: Theme.s(8); color: Theme.fill
      T { x: Theme.s(12); y: Theme.s(8); text: Tr.t("day.today") + " " + Tr.t("date.md").arg(Number(cp.today.slice(5, 7))).arg(Number(cp.today.slice(8))) + " " + Tr.t("wd." + U.weekday(cp.today)); font.weight: Font.DemiBold; font.pixelSize: Theme.small }
      T { anchors.right: parent.right; anchors.rightMargin: Theme.s(12); y: Theme.s(8); font.pixelSize: Theme.small; color: Theme.dim
          text: !cp.dT ? "…" : (cp.dT.stats.runs === 0 ? Tr.t("panel.todayNone") : Tr.t("day.recorded").arg(U.dur(cp.dT.stats.recMs, Tr))) }
      LaneTrack {
        id: todayTrack
        x: Theme.s(12); y: Theme.s(32); width: parent.width - Theme.s(24)
        laneH: Theme.s(8); gap: Theme.s(3)
        day: cp.dT
        t0: U.dayStart(cp.today); t1: U.dayStart(U.addDays(cp.today, 1))
        nowMs: ReEng.now()
        playKey: cp.p.date === cp.today ? (cp.p.runKey || "") : ""
        playPos: cp.p.date === cp.today && ReEng.active ? ReEng.posMs() : -1
        showHiddenNote: false
        onPick: function(ms, lane, key, dbl) { cp.openFull({ date: cp.today, ms: ms }) }
      }
      Repeater { model: [0, 6, 12, 18, 24]
        delegate: T { required property int modelData; x: todayTrack.x + todayTrack.width * modelData / 24 - width / 2; y: Theme.s(58); text: U.pad2(modelData); font.pixelSize: Theme.caption; color: Theme.faint } }
    }

    SearchField {
      id: search
      width: parent.width
      placeholder: Tr.t("panel.searchPlaceholder")
      count: cp.busy ? "…" : (cp.results ? Tr.t("search.count").arg(cp.results.total) : "")
      onTextChanged: cp.q = text
      // 在搜索框里：↑↓ 选择、↵ 就地播放、Esc 先清空再关面板、Tab 回到列表
      onMoved: function(dy) { cp.moveSel(dy) }
      onNext: function(back) { cp.playRow(cp.sel) }
      onEscaped: cp.closeRequested()
      onTabbed: function(dir) { cp.releaseFocus() }
    }

    // 标题行
    Item {
      width: parent.width; height: Theme.s(18)
      T { text: cp.searching ? Tr.t("panel.results").arg(cp.results ? cp.results.total : "…") : Tr.t("panel.recent"); font.weight: Font.DemiBold; font.pixelSize: Theme.small }
      T { visible: cp.searching; anchors.right: parent.right; text: Tr.t("panel.openAll"); color: Theme.accent; font.pixelSize: Theme.small
          MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: cp.openFull({ q: cp.q }) } }
    }

    // 最近片段 / 搜索结果
    Column {
      width: parent.width
      spacing: Theme.s(2)
      Repeater {
        model: cp.searching ? cp.hits.slice(0, cp.maxRows) : cp.recent.slice(0, cp.maxRows)
        delegate: Rectangle {
          id: rowR
          required property var modelData
          required property int index
          readonly property bool isHit: cp.searching
          readonly property var it: isHit ? null : modelData.it
          readonly property bool playingThis: ReEng.active && (isHit ? (cp.p.date === modelData.date && Math.abs(ReEng.posMs() - modelData.ms) < 30000) : (cp.p.date === modelData.date && (cp.p.runKeys && cp.p.runKeys.length ? cp.p.runKeys : [cp.p.runKey]).some(function(k) { return rowR.it.runs.indexOf(k) !== -1 })))
          width: parent.width
          height: isHit ? txt.implicitHeight + Theme.s(28) : Theme.s(48)
          radius: Theme.s(8)
          color: playingThis ? Theme.selSoft : (index === cp.sel || rma.containsMouse ? Theme.fill2 : "transparent")
          Row {
            x: Theme.s(8); y: Theme.s(7); spacing: Theme.s(6)
            Repeater { model: rowR.isHit ? [rowR.modelData.lane] : rowR.it.lanes
              delegate: Glyph { required property string modelData; g: modelData === "sys" ? "" : ""; font.pixelSize: Theme.small; width: Theme.s(14) } }
            T { text: rowR.isHit ? cp.dayLabel(rowR.modelData.date) + U.hms(rowR.modelData.ms) + "  " + (rowR.modelData.sp || "")
                                  : cp.dayLabel(rowR.modelData.date) + U.hm(rowR.it.s) + " – " + U.hm(rowR.it.e)
                font.weight: rowR.isHit ? Font.Normal : Font.DemiBold; font.pixelSize: rowR.isHit ? Theme.small : Theme.body; color: rowR.isHit ? Theme.dim : Theme.fg }
          }
          T { visible: !rowR.isHit && !(rma.containsMouse || index === cp.sel); anchors.right: parent.right; anchors.rightMargin: Theme.s(10); y: Theme.s(7); font.pixelSize: Theme.small; color: Theme.dim
              text: rowR.isHit ? "" : U.dur(rowR.it.e - rowR.it.s, Tr) }
          Rectangle {
            visible: rma.containsMouse || index === cp.sel
            anchors.right: parent.right; anchors.rightMargin: Theme.s(8); anchors.verticalCenter: parent.verticalCenter
            width: Theme.s(26); height: width; radius: width / 2; color: Theme.accent
            Glyph { anchors.centerIn: parent; anchors.horizontalCenterOffset: 1; g: rowR.playingThis && cp.p.state === "playing" ? "" : ""; color: Theme.bg; font.pixelSize: Theme.small }
          }
          Text {
            id: txt
            visible: rowR.isHit
            x: Theme.s(8); y: Theme.s(24); width: parent.width - Theme.s(48)
            textFormat: Text.StyledText
            text: rowR.isHit ? U.highlight(rowR.modelData.t, cp.q, Theme.hit.toString()) : ""
            wrapMode: Text.Wrap; maximumLineCount: 2; elide: Text.ElideRight
            color: Theme.fg; font.family: Theme.font; font.pixelSize: Theme.body
          }
          T {
            visible: !rowR.isHit
            x: Theme.s(28); y: Theme.s(27); width: parent.width - Theme.s(70); font.pixelSize: Theme.small
            color: rowR.isHit || rowR.it.n > 0 ? Theme.dim : Theme.faint
            text: rowR.isHit ? "" : (rowR.it.n > 0 ? "“" + rowR.it.title + "”" : (rowR.it.textonly ? Tr.t("state.textonly.body") : (rowR.it.pending ? Tr.t("state.pending.body") : (rowR.it.unknown ? Tr.t("state.unknown.body") : Tr.t("state.notext.body")))))
          }
          MouseArea { id: rma; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
            onClicked: { cp.sel = index; if (rowR.playingThis) ReEng.toggle(); else cp.playRow(index) } }
        }
      }
      // 空 / 加载
      T { visible: !cp.searching && !cp.dT && !cp.dY; width: parent.width; height: Theme.s(40); text: Tr.t("state.loading"); color: Theme.faint; horizontalAlignment: Text.AlignHCenter }
      T { visible: !cp.searching && cp.dT !== null && cp.dY !== null && cp.recent.length === 0; width: parent.width; height: Theme.s(40); text: Tr.t("panel.noneRecent"); color: Theme.faint; horizontalAlignment: Text.AlignHCenter }
      T { visible: cp.searching && cp.results && cp.results.total === 0; width: parent.width; height: Theme.s(40); text: Tr.t("search.none").arg(cp.q); color: Theme.faint; horizontalAlignment: Text.AlignHCenter }
      T { visible: cp.searching && cp.results && cp.hits.length > cp.maxRows; width: parent.width; height: Theme.s(20); text: Tr.t("panel.more").arg(cp.hits.length - cp.maxRows); color: Theme.faint; horizontalAlignment: Text.AlignHCenter; font.pixelSize: Theme.small }
    }

    // 迷你播放条
    Rectangle {
      visible: ReEng.active || cp.p.state === "ended" || cp.p.state === "error"
      width: parent.width; height: Theme.s(84); radius: Theme.s(10)
      color: Theme.selSoft; border.width: 1; border.color: Theme.a(Theme.accent, 0.4)
      Row {
        x: Theme.s(12); y: Theme.s(8); spacing: Theme.s(6)
        Repeater { model: cp.p.lanes && cp.p.lanes.length ? cp.p.lanes : [cp.p.lane === "sys" ? "sys" : "mic"]
          delegate: Glyph { required property string modelData; g: modelData === "sys" ? "" : ""; color: Theme.accent; font.pixelSize: Theme.small } }
        T { text: (cp.p.date ? cp.dayLabel(cp.p.date) : "") + U.hm(cp.p.runS) + " · " + (cp.p.title || Tr.t("state.notext.short")); font.weight: Font.DemiBold; width: Theme.s(300) }
      }
      Rectangle {
        id: mbar
        x: Theme.s(12); y: Theme.s(32); width: parent.width - Theme.s(24); height: 4; radius: 2; color: Theme.line
        readonly property real f: cp.p.runE > cp.p.runS ? U.clamp((ReEng.posMs() - cp.p.runS) / (cp.p.runE - cp.p.runS), 0, 1) : 0
        Rectangle { width: parent.width * mbar.f; height: 4; radius: 2; color: Theme.accent }
        MouseArea { anchors.fill: parent; anchors.margins: -6; cursorShape: Qt.PointingHandCursor
                    onClicked: function(m) { ReEng.seek(cp.p.runS + U.clamp(m.x / mbar.width, 0, 1) * (cp.p.runE - cp.p.runS)) } }
      }
      T { x: Theme.s(12); y: Theme.s(40); text: cp.p.state === "error" ? Tr.t("player.err.audio") : U.hms(ReEng.posMs()); font.pixelSize: Theme.small; color: cp.p.state === "error" ? Theme.err : Theme.dim }
      T { anchors.right: parent.right; anchors.rightMargin: Theme.s(12); y: Theme.s(40); text: U.hms(cp.p.runE); font.pixelSize: Theme.small; color: Theme.faint }
      Row {
        x: Theme.s(8); y: Theme.s(54); spacing: Theme.s(4)
        Btn { flat: true; g: ""; text: "5"; size: Theme.small; implicitHeight: Theme.s(24); onClicked: ReEng.seekRel(-5000) }
        Btn { primary: true; g: cp.p.state === "playing" ? "" : ""; implicitHeight: Theme.s(24); onClicked: ReEng.toggle() }
        Btn { flat: true; g: ""; text: "5"; size: Theme.small; implicitHeight: Theme.s(24); onClicked: ReEng.seekRel(5000) }
        Btn { text: (cp.p.speed || 1) + "×"; implicitHeight: Theme.s(24); size: Theme.small
              onClicked: { var sp = [1, 1.25, 1.5, 2, 0.75], i = sp.indexOf(cp.p.speed || 1); ReEng.setSpeed(sp[(i + 1) % sp.length]) } }
      }
      T { anchors.right: parent.right; anchors.rightMargin: Theme.s(12); y: Theme.s(58); text: Tr.t("panel.full") + " ↗"; color: Theme.accent; font.pixelSize: Theme.small
          MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: cp.full() } }
    }

    // 底部
    Rectangle { width: parent.width; height: 1; color: Theme.line }
    Item {
      width: parent.width; height: Theme.s(28)
      T { anchors.verticalCenter: parent.verticalCenter; text: Tr.t("panel.keys"); font.pixelSize: Theme.small; color: Theme.faint; width: parent.width - fb.width - 8 }
      Btn { id: fb; anchors.right: parent.right; anchors.verticalCenter: parent.verticalCenter; text: Tr.t("panel.full") + " ↗"; onClicked: cp.full() }
    }
  }
}
