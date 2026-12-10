import QtQuick
import "."
import "Util.js" as U

// 搜索结果：按天分组，关键词加粗着色；点一条＝切到那天、选中片段、停在该句前
Item {
  id: sr
  property var result: null
  property string q: ""
  property real selectedMs: -1
  property bool compact: false
  signal picked(var hit)
  signal activated(var hit)
  readonly property var flat: {
    var out = []
    if (!result) return out
    for (var i = 0; i < result.groups.length; i++) {
      out.push({ header: true, date: result.groups[i].date, n: result.groups[i].hits.length })
      for (var j = 0; j < result.groups[i].hits.length; j++) out.push(result.groups[i].hits[j])
    }
    return out
  }
  readonly property var hitsOnly: flat.filter(function(h) { return !h.header })
  function step(dir) {
    var hs = hitsOnly
    if (!hs.length) return
    var i = -1
    for (var k = 0; k < hs.length; k++) if (Math.abs(hs[k].ms - selectedMs) < 1) i = k
    i = i < 0 ? 0 : (i + dir + hs.length) % hs.length
    picked(hs[i])
  }
  function dayLabel(d) {
    var t = ReEng.today()
    if (d === t) return Tr.t("day.today") + " " + fmtDate(d)
    if (d === U.addDays(t, -1)) return Tr.t("day.yesterday") + " " + fmtDate(d)
    return fmtDate(d)
  }
  function fmtDate(d) { var p = d.split("-"); return Tr.t("date.md").arg(Number(p[1])).arg(Number(p[2])) + " " + Tr.t("wd." + U.weekday(d)) }

  ListView {
    id: list
    anchors.fill: parent
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    model: sr.flat
    delegate: Item {
      id: rowItem
      required property var modelData
      width: list.width
      height: modelData.header ? Theme.s(26) : txt.implicitHeight + Theme.s(30)
      T { visible: !!rowItem.modelData.header; y: Theme.s(8); text: rowItem.modelData.header ? sr.dayLabel(rowItem.modelData.date) + " · " + rowItem.modelData.n : ""; font.pixelSize: Theme.small; color: Theme.faint; font.weight: Font.DemiBold }
      Rectangle {
        visible: !rowItem.modelData.header
        anchors.fill: parent; anchors.bottomMargin: Theme.s(3)
        radius: Theme.s(7)
        readonly property bool sel: Math.abs((rowItem.modelData.ms || 0) - sr.selectedMs) < 1
        color: sel ? Theme.selSoft : (hma.containsMouse ? Theme.fill2 : "transparent")
        Rectangle { visible: parent.sel; y: Theme.s(6); width: 3; height: parent.height - Theme.s(12); radius: 1.5; color: Theme.accent }
        Row {
          x: Theme.s(10); y: Theme.s(6); spacing: Theme.s(6)
          T { text: U.hms(rowItem.modelData.ms || 0); font.pixelSize: Theme.small; color: Theme.dim }
          Glyph { g: rowItem.modelData.lane === "sys" ? "" : ""; font.pixelSize: Theme.small; color: Theme.faint }
          T { text: rowItem.modelData.sp || ""; font.pixelSize: Theme.small; color: Theme.dim }
        }
        Text {
          id: txt
          x: Theme.s(10); y: Theme.s(24); width: parent.width - Theme.s(20)
          textFormat: Text.StyledText
          text: U.highlight(rowItem.modelData.t || "", sr.q, Theme.hit.toString())
          wrapMode: Text.Wrap
          maximumLineCount: 2
          elide: Text.ElideRight
          color: Theme.fg
          font.family: Theme.font
          font.pixelSize: Theme.body
        }
        MouseArea { id: hma; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                    onClicked: sr.picked(rowItem.modelData); onDoubleClicked: sr.activated(rowItem.modelData) }
      }
    }
  }
}
