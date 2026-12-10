import QtQuick
import Quickshell
import qs.Commons
import qs.Ui
import "qml"
import "qml/Util.js" as U

// 顶栏入口：左键紧凑面板；右键完整回溯；中键播放 / 暂停；播放中滚轮前后 5 秒。
// 登录时不启动数据桥；第一次打开面板（或窗口）才拉起，空闲 15 分钟自行退出。
Panel {
  id: root
  moduleName: "io.github.zzhan111.reeng"
  ipcTarget: ""
  manageIpc: false

  // 预览时注入：在预览进程里打开窗口；正式运行时走 omarchy-shell summon
  property var openFullHandler: null
  property alias compactPanel: compact

  readonly property bool vertical: !!(bar && bar.vertical)
  readonly property var st: ReEng.status
  readonly property var pl: ReEng.player
  readonly property string iconState: ReEng.playing ? "playing"
    : (st.win === "offline" || st.win === "unconfigured" ? "offline"
    : (st.win === "error" ? "error"
    : (ReEng.recordingAlert && st.stalledMin >= 15 ? "stalled"
    : (ReEng.wanted && !ReEng.connected ? "syncing" : "idle"))))

  implicitWidth: vertical ? (bar ? bar.barSize : Style.bar.sizeHorizontal) : btn.implicitWidth
  implicitHeight: vertical ? btn.implicitHeight : (bar ? bar.barSize : Style.bar.sizeHorizontal)

  function full(payload) {
    var json = JSON.stringify(payload || {})
    if (typeof openFullHandler === "function") openFullHandler(json)
    else Quickshell.execDetached(["omarchy-shell", "shell", "summon", "io.github.zzhan111.reeng", json])
    close()
  }

  function tooltip() {
    var lines = [Tr.t("app.name") + " · " + (st.win === "online" ? Tr.t("status.online.short") : (st.win === "offline" ? Tr.t("status.offline.short") : (st.win === "error" ? Tr.t("status.error") : (st.win === "unconfigured" ? Tr.t("status.unconfigured") : Tr.t("status.unknown")))))]
    if (ReEng.active) lines.push(Tr.t("bar.playing").arg(U.hms(ReEng.posMs())).arg(pl.speed || 1))
    lines.push(Tr.t("bar.keys"))
    return lines.join("\n")
  }

  BarIconButton {
    id: btn
    anchors.centerIn: parent
    bar: root.bar
    dimmed: root.iconState === "offline"
    tooltipText: root.tooltip()
    iconComponent: root.iconState === "playing" ? eqIcon : logoIcon
    onPressed: function(b) {
      if (b === Qt.LeftButton) root.toggle()
      else if (b === Qt.RightButton) root.full({})
      else if (b === Qt.MiddleButton) { if (ReEng.active || ReEng.player.state === "ended") ReEng.toggle() }
    }
    onWheelMoved: function(d) { if (ReEng.active) ReEng.seekRel(d > 0 ? 5000 : -5000) }
  }
  // 状态角标
  Rectangle {
    visible: root.iconState === "syncing" || root.iconState === "error" || root.iconState === "stalled"
    width: 6; height: 6; radius: 3
    x: btn.x + btn.width / 2 + 5; y: btn.y + btn.height / 2 - 9
    color: root.iconState === "error" ? Theme.err : Theme.warn
  }
  Rectangle {
    visible: root.iconState === "offline"
    width: 16; height: 1.6; rotation: -45
    x: btn.x + btn.width / 2 - 8; y: btn.y + btn.height / 2
    color: root.bar ? root.bar.barForeground : Color.foreground
  }

  Component { id: logoIcon; ReEngIcon { width: 15; height: 15; color: root.bar ? root.bar.barForeground : Color.foreground } }
  Component {
    id: eqIcon
    Item {
      width: 15; height: 15
      Repeater {
        model: [0.45, 0.9, 0.35, 0.7]
        delegate: Rectangle {
          required property real modelData
          required property int index
          x: index * 3.9; width: 2.4; radius: 1
          height: 15 * modelData; y: 15 - height
          color: Theme.accent
          SequentialAnimation on height {
            running: ReEng.playing && Style.duration(100) > 0
            loops: Animation.Infinite
            NumberAnimation { to: 15 * (0.3 + 0.7 * ((index * 37) % 10) / 10); duration: 260 + index * 60 }
            NumberAnimation { to: 15 * modelData; duration: 240 + index * 50 }
          }
        }
      }
    }
  }

  onOpenedChanged: if (opened) compact.activate()

  KeyboardPanel {
    id: panel
    anchorItem: btn
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keys
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(compact.implicitHeight + Style.space(8), Style.space(560))

    PanelKeyCatcher {
      id: keys
      anchors.fill: parent
      onCloseRequested: compact.esc()
      onMoveRequested: function(dx, dy) {
        if (dy !== 0) compact.moveSel(dy)
        else if (ReEng.active) ReEng.seekRel(dx * 5000)
      }
      onReturnRequested: { root.ret = true; compact.playRow(compact.sel) }
      onActivateRequested: { if (root.ret) { root.ret = false; return } compact.space() }
      onTextKey: function(t, mods) { compact.textKey(t) }
      onTabRequested: function(dir) { compact.focusSearch() }
    }
    Flickable {
      anchors.fill: parent
      contentWidth: width
      contentHeight: compact.implicitHeight
      clip: true
      boundsBehavior: Flickable.StopAtBounds
      interactive: contentHeight > height
      CompactPanel {
        id: compact
        width: parent.width
        onOpenFull: function(p) { root.full(p) }
        onCloseRequested: root.close()
        onReleaseFocus: keys.forceActiveFocus()
      }
    }
  }
  property bool ret: false
}
