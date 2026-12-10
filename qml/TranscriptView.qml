import QtQuick
import Quickshell
import "."
import "Util.js" as U

// 转写：点哪句就从哪句听。当前句高亮并跟随；手动滚动后暂停跟随，出现“回到当前句”。
Item {
  id: tv
  property var day: null
  property var item: null
  property string src: "all"
  property string q: ""
  property real focusMs: -1        // 搜索结果点中的那句
  property bool showHeader: true
  property bool follow: true
  property real clickedMs: -1
  // 键盘光标（转写区域获得焦点时：↑ ↓ 移动，↵ 从这句播）
  property int kbCursor: -1
  property bool showCursor: false
  signal playNoText()

  readonly property var p: ReEng.player
  readonly property var allLines: {
    if (!day || !item) return []
    var runs = item.runs, out = []
    var ls = day.lines || []
    for (var i = 0; i < ls.length; i++) if (runs.indexOf(ls[i].run) !== -1) out.push(ls[i])
    return out
  }
  readonly property var lines: allLines.filter(function(l) { return U.laneOk(l.lane, tv.src) })
  readonly property int hiddenCount: allLines.length - lines.length
  // 混播时播放器同时播这张卡里的几段（runKeys）
  readonly property bool mine: !!(p && day && item && p.date === day.date && (p.state === "playing" || p.state === "paused" || p.state === "ended")
                                  && (p.runKeys && p.runKeys.length ? p.runKeys : [p.runKey]).some(function(k) { return item.runs.indexOf(k) !== -1 }))
  readonly property int cur: mine ? U.lineAt(lines, ReEng.posMs() + 250) : -1
  readonly property var run0: day && item ? day.runs.filter(function(r) { return item.runs.indexOf(r.key) !== -1 }) : []

  // 来源为“全部”时不指定哪一路：同一时段两路都有就混播；选了来源就只播那一路
  function playLine(l) {
    clickedMs = l.ms
    kbCursor = -1
    ReEng.play(day.date, Math.max(item.s, l.ms - 500), src !== "all" ? l.lane : null, src !== "all" ? [src] : null, false)
    follow = true
  }
  function cursorStep(dir) {
    if (!lines.length) return
    var base = kbCursor >= 0 ? kbCursor : (cur >= 0 ? cur : (dir > 0 ? -1 : lines.length))
    kbCursor = U.clamp(base + dir, 0, lines.length - 1)
    follow = false
    list.positionViewAtIndex(kbCursor, ListView.Contain)
  }
  function playCursor() {
    var i = kbCursor >= 0 ? kbCursor : cur
    if (i >= 0 && i < lines.length) playLine(lines[i])
    else if (item && !lines.length) playNoText()
  }
  onItemChanged: kbCursor = -1
  // 验收脚本用：把第 i 句滚到可见处，返回它在 target 里的位置和开始时间（不含文字）
  function lineRect(i, target) {
    if (i < 0 || i >= lines.length) return null
    follow = false
    list.positionViewAtIndex(i, ListView.Center)
    var it = list.itemAtIndex(i)
    if (!it) return null
    var p = it.mapToItem(target, 0, 0)
    return { x: Math.round(p.x + it.width / 2), y: Math.round(p.y + it.height / 2), ms: lines[i].ms, lane: lines[i].lane, n: lines.length }
  }
  function copyLine(l) { Quickshell.clipboardText = "[" + U.hms(l.ms) + "] " + l.t }
  function copyCurrent() { if (cur >= 0) copyLine(lines[cur]) }
  function lineStep(dir) {
    var i = cur >= 0 ? cur + dir : (dir > 0 ? 0 : lines.length - 1)
    if (i >= 0 && i < lines.length) playLine(lines[i])
  }

  onCurChanged: if (follow && cur >= 0) list.positionViewAtIndex(cur, ListView.Contain)
  onFocusMsChanged: {
    if (focusMs < 0) return
    var i = U.lineAt(lines, focusMs + 1)
    if (i >= 0) Qt.callLater(function() { list.positionViewAtIndex(i, ListView.Center) })
  }

  // 头部
  Item {
    id: head
    visible: tv.showHeader && tv.item !== null
    width: parent.width
    height: visible ? Theme.s(44) : 0
    T { id: ht; x: Theme.s(4); y: Theme.s(4); width: parent.width - fol.width - Theme.s(12); font.weight: Font.DemiBold; font.pixelSize: Theme.sub
        text: tv.item ? U.hm(tv.item.s) + " – " + U.hm(tv.item.e) + " · " + (tv.item.title || Tr.t("state.notext.short")) : "" }
    T { x: Theme.s(4); anchors.top: ht.bottom; anchors.topMargin: 2; width: ht.width; font.pixelSize: Theme.small; color: Theme.dim
        text: tv.item ? tv.item.lanes.map(function(l) { return Tr.t(l === "sys" ? "lane.sys" : "lane.mic") }).join(" + ") + " · " + U.dur(tv.item.e - tv.item.s, Tr) + " · " + Tr.t("tx.count").arg(tv.lines.length) : "" }
    Row {
      id: fol
      anchors.right: parent.right; anchors.rightMargin: Theme.s(4); y: Theme.s(6)
      spacing: Theme.s(6)
      Rectangle {
        width: Theme.s(28); height: Theme.s(16); radius: height / 2; anchors.verticalCenter: parent.verticalCenter
        color: tv.follow ? Theme.accent : Theme.line
        Rectangle { width: Theme.s(12); height: width; radius: width / 2; color: Theme.bg; y: 2; x: tv.follow ? parent.width - width - 2 : 2 }
        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: tv.follow = !tv.follow }
      }
      T { text: Tr.t("tx.follow"); font.pixelSize: Theme.small; color: Theme.dim; anchors.verticalCenter: parent.verticalCenter }
    }
  }

  Rectangle {
    id: hiddenNote
    visible: tv.hiddenCount > 0
    anchors.top: head.bottom
    width: parent.width; height: visible ? Theme.s(26) : 0; radius: Theme.s(6); color: Theme.fill
    T { x: Theme.s(10); anchors.verticalCenter: parent.verticalCenter; font.pixelSize: Theme.small; color: Theme.dim
        text: Tr.t(tv.src === "mic" ? "tx.hidden.sys" : "tx.hidden.mic").arg(tv.hiddenCount) }
  }

  Rectangle {
    id: toNote
    visible: tv.run0.length > 0 && tv.run0.every(function(r) { return r.textonly })
    anchors.top: hiddenNote.bottom; anchors.topMargin: visible ? Theme.s(4) : 0
    width: parent.width; height: visible ? Theme.s(26) : 0; radius: Theme.s(6); color: Theme.fill2
    T { x: Theme.s(10); anchors.verticalCenter: parent.verticalCenter; font.pixelSize: Theme.small; color: Theme.dim; text: Tr.t("tx.textonly") }
  }

  ListView {
    id: list
    anchors.top: toNote.bottom; anchors.topMargin: Theme.s(4)
    anchors.bottom: parent.bottom
    width: parent.width
    clip: true
    model: tv.lines
    boundsBehavior: Flickable.StopAtBounds
    reuseItems: true
    onMovementStarted: tv.follow = false
    delegate: Rectangle {
      id: row
      required property var modelData
      required property int index
      readonly property bool isCur: index === tv.cur
      readonly property bool past: tv.cur >= 0 && index < tv.cur
      readonly property bool isFocus: tv.focusMs >= 0 && Math.abs(modelData.ms - tv.focusMs) < 600
      width: list.width
      height: txt.implicitHeight + Theme.s(26)
      radius: Theme.s(7)
      color: isCur ? Theme.selSoft : (isFocus ? Theme.a(Theme.hit, 0.12) : (rma.containsMouse ? Theme.fill : "transparent"))
      Rectangle { visible: row.isCur; x: 0; y: Theme.s(6); width: 3; height: parent.height - Theme.s(12); radius: 1.5; color: Theme.accent }
      Rectangle { visible: tv.showCursor && row.index === tv.kbCursor; anchors.fill: parent; anchors.margins: 1; radius: parent.radius; color: "transparent"; border.width: 2; border.color: Theme.accent }
      Item {
        id: lead
        x: Theme.s(10); y: Theme.s(7)
        width: Theme.s(74); height: Theme.s(16)
        Glyph { visible: rma.containsMouse && !row.isCur && !(ReEng.player.state === "loading" && tv.clickedMs === row.modelData.ms); g: ""; color: Theme.accent; font.pixelSize: Theme.body; anchors.verticalCenter: parent.verticalCenter }
        Glyph { id: spin; visible: ReEng.player.state === "loading" && tv.clickedMs === row.modelData.ms; g: ""; color: Theme.accent; font.pixelSize: Theme.small; anchors.verticalCenter: parent.verticalCenter
                RotationAnimation on rotation { running: spin.visible; from: 0; to: 360; duration: 900; loops: Animation.Infinite } }
        T { x: rma.containsMouse || (ReEng.player.state === "loading" && tv.clickedMs === row.modelData.ms) ? Theme.s(16) : 0; anchors.verticalCenter: parent.verticalCenter
            text: (row.modelData.ax ? "≈" : "") + U.hms(row.modelData.ms); font.pixelSize: Theme.small; color: row.isCur ? Theme.accent : Theme.faint }
      }
      Glyph { id: lg; anchors.left: lead.right; anchors.verticalCenter: lead.verticalCenter; g: row.modelData.lane === "sys" ? "" : ""; font.pixelSize: Theme.small; color: Theme.faint; width: Theme.s(16) }
      T { anchors.left: lg.right; anchors.leftMargin: Theme.s(4); anchors.verticalCenter: lead.verticalCenter; width: Theme.s(90)
          text: row.modelData.sp !== "" ? row.modelData.sp : Tr.t(row.modelData.lane === "sys" ? "lane.sys" : "lane.mic"); font.pixelSize: Theme.small; color: Theme.dim; font.weight: row.isCur ? Font.DemiBold : Font.Normal }
      Text {
        id: txt
        x: Theme.s(10); y: Theme.s(24)
        width: row.width - Theme.s(20)
        // 关键词高亮：Util.highlight 先把所有标记字符转义，再只加 <b><font>
        textFormat: tv.q !== "" ? Text.StyledText : Text.PlainText
        text: tv.q !== "" ? U.highlight(row.modelData.t, tv.q, Theme.hit.toString()) : row.modelData.t
        wrapMode: Text.Wrap
        color: row.past ? Theme.dim : Theme.fg
        font.family: Theme.font
        font.pixelSize: Theme.sub
        font.weight: row.isCur ? Font.DemiBold : Font.Normal
      }
      Row {
        visible: rma.containsMouse
        anchors.right: parent.right; anchors.rightMargin: Theme.s(8); y: Theme.s(5)
        spacing: Theme.s(4)
        Btn { flat: true; implicitHeight: Theme.s(20); text: Tr.t("tx.copy"); size: Theme.caption; onClicked: tv.copyLine(row.modelData) }
      }
      MouseArea { id: rma; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; acceptedButtons: Qt.LeftButton; z: -1
                  onClicked: tv.playLine(row.modelData) }
    }
  }

  // 回到当前句
  Rectangle {
    visible: !tv.follow && tv.cur >= 0
    anchors.horizontalCenter: parent.horizontalCenter
    anchors.bottom: parent.bottom; anchors.bottomMargin: Theme.s(10)
    width: back.implicitWidth + Theme.s(26); height: Theme.s(28); radius: height / 2
    color: Theme.fg
    T { id: back; anchors.centerIn: parent; text: Tr.t("tx.backToCurrent").arg(tv.cur >= 0 ? U.hms(tv.lines[tv.cur].ms) : ""); color: Theme.bg; font.pixelSize: Theme.small }
    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: { tv.follow = true; list.positionViewAtIndex(tv.cur, ListView.Center) } }
  }

  // 未选中 / 无转写 / 转写取不到
  StateMessage {
    anchors.fill: parent
    visible: !tv.item
    g: ""
    title: Tr.t("tx.empty.title")
    body: tv.day ? Tr.t("tx.empty.stats").arg(tv.day.stats.items).arg(tv.day.stats.withText).arg(tv.day.stats.noText) : ""
  }
  StateMessage {
    anchors.fill: parent
    anchors.topMargin: head.height
    visible: !!tv.item && tv.allLines.length === 0 && !(tv.run0.length && tv.run0.every(function(r) { return r.textonly }))
    readonly property bool txFail: !!(tv.day && !tv.day.txOk)
    g: txFail ? "" : ""
    title: txFail ? Tr.t("tx.fail.title") : Tr.t("tx.notext.title")
    body: txFail ? Tr.t("tx.fail.body") : Tr.t("tx.notext.body")
    actions: tv.item && tv.item.playable ? [{ label: txFail ? Tr.t("action.playAudio") : Tr.t("action.stillPlay"), key: "play", primary: true, g: "" }] : []
    onAction: tv.playNoText()
  }
}
