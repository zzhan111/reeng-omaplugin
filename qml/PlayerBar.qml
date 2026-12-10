import QtQuick
import "."
import "Util.js" as U

// 播放条：始终在底部。没选片段时禁用但占位；播放中显示播放器的片段。
Rectangle {
  id: pb
  property var item: null          // 当前选中的卡（未播放时用它的范围）
  property string date: ""
  property bool compact: false
  property bool showInfo: true
  signal playItem()
  signal prevItem()
  signal nextItem()
  signal openSpeed(Item anchor)

  property alias speedButton: spd
  property alias playButton: playBtn
  property alias barItem: bar
  // 键盘区域 8：←→ 在这些按钮之间移动，↵ 执行（见 MainView）
  readonly property var controls: compact ? [back5, playBtn, fwd5, spd] : [prevB, back5, playBtn, fwd5, nextB, spd, muteB, contRow]
  function activate(i) {
    var c = controls[i]
    if (c === prevB) { if (pb.usable) pb.prevItem() }
    else if (c === back5) { if (pb.active) ReEng.seekRel(-5000) }
    else if (c === playBtn) { if (pb.usable) ((pb.active || pb.p.state === "ended") ? ReEng.toggle() : pb.playItem()) }
    else if (c === fwd5) { if (pb.active) ReEng.seekRel(5000) }
    else if (c === nextB) { if (pb.usable) pb.nextItem() }
    else if (c === spd) pb.openSpeed(spd)
    else if (c === muteB) ReEng.setMute(!pb.p.muted)
    else if (c === contRow) ReEng.setContinuous(pb.p.continuous === false)
  }
  function laneText(lanes) { return lanes.map(function(l) { return Tr.t(l === "sys" ? "lane.sys" : "lane.mic") }).join(" + ") }
  readonly property var p: ReEng.player
  readonly property bool active: ReEng.active
  readonly property bool err: p && p.state === "error"
  readonly property real rs: active || err ? (p.runS || 0) : (item ? item.s : 0)
  readonly property real re: active || err ? (p.runE || 0) : (item ? item.e : 0)
  readonly property bool usable: active || item !== null
  property real dragMs: -1
  readonly property real pos: dragMs >= 0 ? dragMs : (active ? ReEng.posMs() : rs)

  implicitHeight: compact ? Theme.s(58) : Theme.s(62)
  color: Theme.fill
  Rectangle { width: parent.width; height: 1; color: Theme.line }

  function errText(code) {
    if (code === "nothing" && ReEng.status.win === "offline") return Tr.t("player.err.offlineNoCache")
    if (code === "offline") return Tr.t("player.err.offline")
    if (code === "audio-missing") return Tr.t("player.err.missing")
    if (code === "nothing") return Tr.t("player.err.nothing")
    if (code === "decode" || code === "player") return Tr.t("player.err.local")
    return Tr.t("player.err.audio")
  }

  Column {
    visible: pb.showInfo && !pb.compact
    x: Theme.s(14)
    anchors.verticalCenter: parent.verticalCenter
    width: Theme.s(190)
    spacing: 2
    T { width: parent.width; font.weight: Font.DemiBold; color: pb.usable ? Theme.fg : Theme.faint
        text: pb.active ? (U.hm(pb.p.runS) + " · " + (pb.p.title || Tr.t("state.notext.short"))) : (pb.item ? U.hm(pb.item.s) + " · " + (pb.item.title || Tr.t("state.notext.short")) : Tr.t("player.none")) }
    T { width: parent.width; font.pixelSize: Theme.small; color: Theme.dim
        text: pb.active ? (pb.p.mix ? Tr.t("lane.mix") : Tr.t(pb.p.lane === "sys" ? "lane.sys" : "lane.mic")) + (pb.p.date ? " · " + pb.p.date.slice(5) : "")
              : (pb.item ? pb.laneText(pb.item.lanes) : Tr.t("player.none.hint")) }
  }

  Row {
    id: ctl
    x: pb.compact || !pb.showInfo ? Theme.s(10) : Theme.s(214)
    anchors.verticalCenter: parent.verticalCenter
    spacing: Theme.s(4)
    Btn { id: prevB; visible: !pb.compact; flat: true; g: ""; enabled: pb.usable; onClicked: pb.prevItem() }
    Btn { id: back5; flat: true; g: ""; text: "5"; size: Theme.small; enabled: pb.active; onClicked: ReEng.seekRel(-5000) }
    Rectangle {
      id: playBtn
      width: Theme.s(34); height: width; radius: width / 2
      color: pb.usable ? Theme.accent : Theme.faint
      anchors.verticalCenter: parent.verticalCenter
      Glyph { anchors.centerIn: parent; anchors.horizontalCenterOffset: pb.p.state === "playing" ? 0 : 1; visible: pb.p.state !== "loading"
              g: pb.p.state === "playing" ? "\uf04c" : "\uf04b"; color: Theme.bg; font.pixelSize: Theme.sub }
      Glyph { anchors.centerIn: parent; visible: pb.p.state === "loading"; g: "\uf110"; color: Theme.bg; font.pixelSize: Theme.sub
              RotationAnimation on rotation { running: pb.p.state === "loading"; from: 0; to: 360; duration: 900; loops: Animation.Infinite } }
      MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; enabled: pb.usable
        onClicked: (pb.active || pb.p.state === "ended") ? ReEng.toggle() : pb.playItem() }
    }
    Btn { id: fwd5; flat: true; g: ""; text: "5"; size: Theme.small; enabled: pb.active; onClicked: ReEng.seekRel(5000) }
    Btn { id: nextB; visible: !pb.compact; flat: true; g: ""; enabled: pb.usable; onClicked: pb.nextItem() }
  }

  T { id: tcur; anchors.left: ctl.right; anchors.leftMargin: Theme.s(10); anchors.verticalCenter: bar.verticalCenter
      text: pb.usable ? U.hms(pb.pos) : "--:--:--"; font.pixelSize: Theme.body; color: pb.usable ? Theme.fg : Theme.faint }

  Item {
    id: bar
    anchors.left: tcur.right; anchors.leftMargin: Theme.s(10)
    anchors.right: tend.left; anchors.rightMargin: Theme.s(10)
    y: pb.compact ? Theme.s(18) : parent.height / 2 - height / 2
    height: Theme.s(18)
    readonly property real span: Math.max(1, pb.re - pb.rs)
    function xOf(ms) { return U.clamp((ms - pb.rs) / span, 0, 1) * width }
    Rectangle { y: parent.height / 2 - 2; width: parent.width; height: 4; radius: 2; color: Theme.line }
    Repeater {
      model: pb.active && pb.p.cached ? pb.p.cached : []
      delegate: Rectangle { required property var modelData; y: bar.height / 2 - 2; x: bar.xOf(modelData[0]); width: Math.max(1, bar.xOf(modelData[1]) - x); height: 4; radius: 2; color: Theme.faint }
    }
    Rectangle { visible: pb.usable; y: parent.height / 2 - 2; width: bar.xOf(pb.pos); height: 4; radius: 2; color: Theme.accent }
    Rectangle {
      visible: pb.usable
      x: bar.xOf(pb.pos) - width / 2; y: parent.height / 2 - height / 2
      width: pb.dragMs >= 0 ? Theme.s(14) : Theme.s(10); height: width; radius: width / 2
      color: pb.dragMs >= 0 ? Theme.bg : Theme.accent
      border.width: pb.dragMs >= 0 ? 3 : 2
      border.color: pb.dragMs >= 0 ? Theme.accent : Theme.bg
    }
    Rectangle {
      visible: pb.dragMs >= 0
      x: U.clamp(bar.xOf(pb.dragMs) - width / 2, -20, bar.width - width + 20); y: -height - Theme.s(6)
      width: bub.implicitWidth + Theme.s(16); height: Theme.s(36); radius: Theme.s(6); color: Theme.fg
      Column { id: bub; anchors.centerIn: parent
        T { anchors.horizontalCenter: parent.horizontalCenter; text: U.hms(pb.dragMs); color: Theme.bg; font.weight: Font.DemiBold }
        T { anchors.horizontalCenter: parent.horizontalCenter; text: Tr.t("player.release"); color: Theme.a(Theme.bg, 0.75); font.pixelSize: Theme.caption } }
    }
    MouseArea {
      anchors.fill: parent; anchors.topMargin: -6; anchors.bottomMargin: -6
      enabled: pb.active
      cursorShape: Qt.PointingHandCursor
      function msAt(x) { return pb.rs + U.clamp(x / bar.width, 0, 1) * bar.span }
      onPressed: function(m) { pb.dragMs = msAt(m.x) }
      onPositionChanged: function(m) { if (pressed) pb.dragMs = msAt(m.x) }
      onReleased: function(m) { ReEng.seek(msAt(m.x)); pb.dragMs = -1 }
      onCanceled: pb.dragMs = -1
    }
  }

  T { id: tend; anchors.right: right.left; anchors.rightMargin: Theme.s(10); anchors.verticalCenter: bar.verticalCenter
      text: pb.usable ? U.hms(pb.re) : "--:--:--"; color: Theme.faint; font.pixelSize: Theme.body }

  Row {
    id: right
    anchors.right: parent.right; anchors.rightMargin: Theme.s(10)
    anchors.verticalCenter: bar.verticalCenter
    spacing: Theme.s(6)
    Btn { id: spd; text: (pb.p.speed || 1) + "×"; checked: false; implicitWidth: Theme.s(48); onClicked: pb.openSpeed(spd) }
    Btn { id: muteB; visible: !pb.compact; flat: true; g: pb.p.muted ? "" : ""; onClicked: ReEng.setMute(!pb.p.muted) }
    Row {
      id: contRow
      visible: !pb.compact
      spacing: Theme.s(4)
      anchors.verticalCenter: parent.verticalCenter
      Rectangle {
        width: Theme.s(28); height: Theme.s(16); radius: height / 2
        anchors.verticalCenter: parent.verticalCenter
        color: pb.p.continuous !== false ? Theme.accent : Theme.line
        Rectangle { width: Theme.s(12); height: width; radius: width / 2; color: Theme.bg; y: 2; x: pb.p.continuous !== false ? parent.width - width - 2 : 2 }
        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: ReEng.setContinuous(pb.p.continuous === false) }
      }
      T { text: Tr.t("player.continuous"); font.pixelSize: Theme.small; color: Theme.dim; anchors.verticalCenter: parent.verticalCenter }
    }
  }

  // 出错：盖在进度条位置上，给“重试”
  Rectangle {
    visible: pb.err
    anchors.left: tcur.left; anchors.right: tend.right
    anchors.verticalCenter: bar.verticalCenter
    height: Theme.s(28); radius: Theme.s(6)
    color: Theme.bg
    border.width: 1
    border.color: Theme.a(Theme.err, 0.5)
    Rectangle { anchors.fill: parent; radius: parent.radius; color: Theme.a(Theme.err, 0.12) }
    T { anchors.left: parent.left; anchors.leftMargin: Theme.s(10); anchors.right: retryBtn.left; anchors.verticalCenter: parent.verticalCenter
        text: pb.err ? pb.errText(pb.p.error ? pb.p.error.code : "") : ""; color: Theme.err; font.pixelSize: Theme.small }
    Btn { id: retryBtn; anchors.right: parent.right; anchors.rightMargin: 3; anchors.verticalCenter: parent.verticalCenter; implicitHeight: Theme.s(20)
          visible: !!(pb.p && pb.p.runS); text: Tr.t("action.retry"); danger: true; onClicked: ReEng.play(pb.p.date, pb.p.posMs || pb.p.runS, pb.p.lane === "mix" ? null : pb.p.lane) }
  }
}
