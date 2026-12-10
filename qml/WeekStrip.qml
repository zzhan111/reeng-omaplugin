import QtQuick
import "."
import "Util.js" as U

// 两区布局：左栏收成一周 7 天的按钮条
Row {
  id: ws
  property string date: ""
  property string cursor: ""
  property bool showCursor: false
  signal picked(string date)
  // 键盘光标移出本周时，跟着光标换周
  readonly property string anchorDate: showCursor && cursor ? cursor : date
  readonly property string monday: anchorDate ? U.addDays(anchorDate, -U.weekday(anchorDate)) : ""
  readonly property var info: { ReEng.daysRev; return ReEng.days }
  spacing: Theme.s(4)
  Btn { flat: true; g: ""; size: Theme.caption; anchors.verticalCenter: parent.verticalCenter; onClicked: ws.picked(U.addDays(ws.date, -7)) }
  Repeater {
    model: 7
    delegate: Rectangle {
      required property int index
      readonly property string d: ws.monday ? U.addDays(ws.monday, index) : ""
      readonly property bool sel: d === ws.date
      readonly property bool future: d > ReEng.today()
      readonly property var v: ws.info[d]
      width: (ws.width - Theme.s(64) - 6 * ws.spacing) / 7
      height: Theme.s(38); radius: Theme.s(6)
      color: sel ? Theme.accent : (wma.containsMouse ? Theme.fill2 : Theme.fill)
      opacity: future ? 0.45 : 1
      T { anchors.horizontalCenter: parent.horizontalCenter; y: Theme.s(4); text: Tr.t("wd.n" + index); font.pixelSize: Theme.caption; color: parent.sel ? Theme.bg : Theme.faint }
      T { anchors.horizontalCenter: parent.horizontalCenter; y: Theme.s(18); text: parent.d ? Number(parent.d.slice(8)) : ""; font.weight: Font.DemiBold; color: parent.sel ? Theme.bg : (parent.v && parent.v.sec > 0 ? Theme.fg : Theme.faint) }
      Rectangle { visible: !!(parent.v && parent.v.sec > 0); anchors.horizontalCenter: parent.horizontalCenter; anchors.bottom: parent.bottom; anchors.bottomMargin: 3; width: 3; height: 3; radius: 1.5; color: parent.sel ? Theme.bg : Theme.dim }
      Rectangle { visible: ws.showCursor && parent.d === ws.cursor; anchors.fill: parent; anchors.margins: -4; radius: Theme.s(6) + 4; color: "transparent"; border.width: 2; border.color: Theme.accent }
      MouseArea { id: wma; anchors.fill: parent; hoverEnabled: true; enabled: !parent.future; cursorShape: Qt.PointingHandCursor; onClicked: ws.picked(parent.d) }
    }
  }
  Btn { flat: true; g: ""; size: Theme.caption; anchors.verticalCenter: parent.verticalCenter; onClicked: ws.picked(U.addDays(ws.date, 7)) }
}
