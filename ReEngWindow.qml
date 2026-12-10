import QtQuick
import Quickshell
import "qml"

// 完整回溯：panel 入口。omarchy-shell shell summon io.github.zzhan111.reeng '{"date":"2026-11-26","at":"14:32:08","q":"…","src":"mic"}'
Item {
  id: root
  property var shell: null
  property bool closingFromHost: false

  function parse(json) { try { var o = JSON.parse(String(json || "{}")); return o && typeof o === "object" ? o : ({}) } catch (e) { return ({}) } }

  function open(payloadJson) {
    closingFromHost = false
    win.visible = true
    var pl = parse(payloadJson)
    Qt.callLater(function() { view.openWith(pl) })
  }

  function close() {
    closingFromHost = true
    win.visible = false
    closingFromHost = false
  }

  // 预览 / 验收脚本用
  function act(json) { return view.act(parse(json)) }

  readonly property var scr: Quickshell.screens.length ? Quickshell.screens[0] : null

  FloatingWindow {
    id: win
    title: Tr.t("app.name") + " · " + Tr.t("app.sub")
    color: Theme.bg
    implicitWidth: Math.min(1180, root.scr ? Math.round(root.scr.width * 0.9) : 1180)
    implicitHeight: Math.min(740, root.scr ? Math.round((root.scr.height - 32) * 0.88) : 740)
    minimumSize: Qt.size(400, 480)
    visible: false
    onVisibleChanged: {
      if (!visible && !root.closingFromHost && root.shell && typeof root.shell.hide === "function") root.shell.hide("io.github.zzhan111.reeng")
    }
    MainView {
      id: view
      anchors.fill: parent
      onCloseRequested: win.visible = false
    }
  }
}
