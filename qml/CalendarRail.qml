import QtQuick
import "."
import "Util.js" as U

// 左栏：月历（有录音的日子下有小点）+ 回到今天 + 最近几天各录了多久
Item {
  id: cr
  property string date: ""
  property string month: date.slice(0, 7)
  // 键盘光标（日历区域或日期弹层获得焦点时显示）
  property string cursor: ""
  property bool showCursor: false
  signal picked(string date)
  readonly property string today: ReEng.today()
  readonly property var dayInfo: { ReEng.daysRev; return ReEng.days }
  function sec(d) { var v = dayInfo[d]; return v ? v.sec : -1 }
  readonly property var cells: {
    var p = month.split("-")
    var first = new Date(Number(p[0]), Number(p[1]) - 1, 1)
    var start = U.addDays(U.dateKey(first), -((first.getDay() + 6) % 7))
    var out = []
    for (var i = 0; i < 42; i++) out.push(U.addDays(start, i))
    return out
  }
  function shiftMonth(n) { var p = month.split("-"); var d = new Date(Number(p[0]), Number(p[1]) - 1 + n, 1); month = U.dateKey(d).slice(0, 7) }
  onDateChanged: month = date.slice(0, 7)
  onCursorChanged: if (showCursor && cursor) month = cursor.slice(0, 7)
  onShowCursorChanged: if (showCursor && cursor) month = cursor.slice(0, 7)

  Column {
    anchors.fill: parent
    anchors.margins: Theme.s(12)
    spacing: Theme.s(6)
    Item {
      width: parent.width; height: Theme.s(22)
      T { text: Tr.t("date.ym").arg(cr.month.slice(0, 4)).arg(Number(cr.month.slice(5, 7))); font.weight: Font.DemiBold; anchors.verticalCenter: parent.verticalCenter }
      Row { anchors.right: parent.right; anchors.verticalCenter: parent.verticalCenter; spacing: 2
        Btn { flat: true; g: ""; size: Theme.caption; implicitHeight: Theme.s(20); onClicked: cr.shiftMonth(-1) }
        Btn { flat: true; g: ""; size: Theme.caption; implicitHeight: Theme.s(20); onClicked: cr.shiftMonth(1) } }
    }
    Grid {
      columns: 7
      width: parent.width
      readonly property real cw: width / 7
      Repeater { model: 7; delegate: T { required property int index; width: parent.cw; height: Theme.s(18); text: Tr.t("wd.n" + index); horizontalAlignment: Text.AlignHCenter; font.pixelSize: Theme.caption; color: Theme.faint } }
      Repeater {
        model: cr.cells
        delegate: Item {
          required property string modelData
          readonly property bool inMonth: modelData.slice(0, 7) === cr.month
          readonly property bool isSel: modelData === cr.date
          readonly property bool isToday: modelData === cr.today
          readonly property bool future: modelData > cr.today
          width: parent.cw; height: Theme.s(26)
          Rectangle { anchors.centerIn: parent; anchors.verticalCenterOffset: -2; width: Theme.s(22); height: width; radius: width / 2
                      color: parent.isSel ? Theme.accent : "transparent"; border.width: parent.isToday && !parent.isSel ? 1.5 : 0; border.color: Theme.accent }
          T { anchors.centerIn: parent; anchors.verticalCenterOffset: -2; text: Number(modelData.slice(8)); font.pixelSize: Theme.small
              color: parent.isSel ? Theme.bg : (parent.isToday ? Theme.accent : (parent.inMonth && !parent.future ? Theme.fg : Theme.faint)); opacity: parent.inMonth ? 1 : 0.5 }
          Rectangle { visible: cr.sec(modelData) > 0; anchors.horizontalCenter: parent.horizontalCenter; anchors.bottom: parent.bottom; width: 3; height: 3; radius: 1.5; color: parent.isSel ? Theme.accent : Theme.dim }
          // 焦点环：2px 强调色，外扩 2px
          Rectangle { visible: cr.showCursor && modelData === cr.cursor; anchors.centerIn: parent; anchors.verticalCenterOffset: -2; width: Theme.s(22) + 8; height: width; radius: width / 2
                      color: "transparent"; border.width: 2; border.color: Theme.accent }
          MouseArea { anchors.fill: parent; enabled: !parent.future; cursorShape: Qt.PointingHandCursor; onClicked: cr.picked(modelData) }
        }
      }
    }
    Row {
      spacing: Theme.s(6)
      T { text: Tr.t("day.backToday"); color: Theme.accent; font.pixelSize: Theme.small; anchors.verticalCenter: parent.verticalCenter
          MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: cr.picked(cr.today) } }
      Rectangle { width: Theme.s(18); height: Theme.s(16); radius: 3; color: "transparent"; border.width: 1; border.color: Theme.line; anchors.verticalCenter: parent.verticalCenter
                  T { anchors.centerIn: parent; text: "T"; font.pixelSize: Theme.caption; color: Theme.dim } }
    }
    Rectangle { width: parent.width; height: 1; color: Theme.line }
    Repeater {
      model: 8
      delegate: Rectangle {
        required property int index
        readonly property string d: U.addDays(cr.today, -index)
        readonly property real s: cr.sec(d)
        width: parent.width; height: Theme.s(38); radius: Theme.s(7)
        color: d === cr.date ? Theme.selSoft : (dma.containsMouse ? Theme.fill : "transparent")
        T { x: Theme.s(8); y: Theme.s(4); width: parent.width - Theme.s(16); font.pixelSize: Theme.small; font.weight: parent.d === cr.date ? Font.DemiBold : Font.Normal
            color: parent.s === 0 ? Theme.faint : Theme.fg
            text: (index === 0 ? Tr.t("day.today") + " · " : (index === 1 ? Tr.t("day.yesterday") + " · " : "")) + Tr.t("date.md").arg(Number(parent.d.slice(5, 7))).arg(Number(parent.d.slice(8))) + " " + Tr.t("wd." + U.weekday(parent.d)) }
        T { x: Theme.s(8); y: Theme.s(21); font.pixelSize: Theme.caption; color: Theme.dim
            text: parent.s < 0 ? "…" : (parent.s === 0 ? Tr.t("day.none") : Tr.t("day.recorded").arg(U.dur(parent.s * 1000, Tr))) }
        Rectangle { visible: parent.s > 0; anchors.right: parent.right; anchors.rightMargin: Theme.s(8); y: Theme.s(26); width: Theme.s(54); height: 4; radius: 2; color: Theme.line
          Rectangle { width: parent.width * Math.min(1, cr.sec(parent.parent.d) / 28800); height: 4; radius: 2; color: parent.parent.d === cr.date ? Theme.accent : Theme.dim } }
        MouseArea { id: dma; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: cr.picked(parent.d) }
      }
    }
  }
}
